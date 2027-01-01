"""Fusion camera-only integration for the DIY magnetic manipulator.
No dependencies outside Fusion's built-in Python. Listener: IPv4 loopback only.
"""
import math
import socket
import threading
import time
import traceback
import adsk.core

PORT = 39221
EVENT_ID = 'DIYManipulatorCameraV012_1c9a98c3'
STALE = 0.50
ROT_RATE = 1.35           # radians per second at full input
PAN_RATE = 0.55           # fraction of visible height per second
ZOOM_RATE = 0.90          # logarithmic zoom rate
# Change individual signs if a direction feels reversed in Fusion.
DIRECTION = (1, 1, 1, 1, 1, 1)

_app = None
_event = None
_handler = None
_receiver = None
_last_step = 0.0
_last_error = 0.0

def add(a,b):
    return tuple(x+y for x,y in zip(a,b))
def sub(a,b):
    return tuple(x-y for x,y in zip(a,b))
def mul(a,s):
    return tuple(x*s for x in a)
def dot(a,b):
    return sum(x*y for x,y in zip(a,b))
def cross(a,b):
    return (a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0])
def norm(a):
    return math.sqrt(dot(a,a))
def unit(a):
    n = norm(a)
    if n < 1e-12 or not math.isfinite(n):
        raise ValueError('Degenerate camera orientation')
    return mul(a,1/n)
def rotate(v,axis,theta):
    # Rodrigues' rotation formula.
    c,s=math.cos(theta),math.sin(theta)
    return add(add(mul(v,c),mul(cross(axis,v),s)),mul(axis,dot(axis,v)*(1-c)))

def camera_step(eye,target,up,values,dt,extents=None,perspective_angle=0.6):
    """Pure camera math. Current target remains the orbit pivot.
    extents=(width,height) for orthographic; None for perspective.
    Returns (eye, target, up, extents), in Fusion world units.
    """
    dt = max(0.0,min(.08,float(dt)))
    rx,ry,rz,tx,ty,tz = [max(-1.,min(1.,x))*sgn for x,sgn in zip(values,DIRECTION)]
    offset=sub(eye,target)
    distance=norm(offset)
    back=unit(offset)
    right=unit(cross(up,back))
    up=unit(cross(back,right))
    # Camera moves inversely to the object in the preview: screen-local rotations.
    omega=add(add(mul(right,-rx),mul(up,-ry)),mul(back,rz))
    theta=norm(omega)*ROT_RATE*dt
    if theta>1e-12:
        axis=unit(omega)
        back=unit(rotate(back,axis,theta))
        up=rotate(up,axis,theta)
        right=unit(cross(up,back))
        up=unit(cross(back,right))
    factor=math.exp(tz*ZOOM_RATE*dt)
    if extents is not None:
        w,h=extents
        if not (math.isfinite(w) and math.isfinite(h) and w>0 and h>0):
            raise ValueError('Invalid orthographic extent')
        # Preserve aspect ratio; do not jump to a different scale on rotation.
        factor=max(1e-5/min(w,h),min(1e7/max(w,h),factor)) if 1e-5<=min(w,h) and max(w,h)<=1e7 else factor
        extent=(w*factor,h*factor)
        visible_height=h
    else:
        angle=max(.02,min(2.8,perspective_angle))
        visible_height=2*distance*math.tan(angle/2)
        extent=None
        if tz:
            distance=max(1e-5,min(1e7,distance*factor))
    # Shift the camera oppositely to the desired visible motion.
    pan=add(mul(right,-tx*visible_height*PAN_RATE*dt),
            mul(up,-ty*visible_height*PAN_RATE*dt))
    target=add(target,pan)
    eye=add(target,mul(back,distance))
    return eye,target,up,extent

def parse_packet(data):
    if len(data)>200:
        return None
    try:
        parts=data.decode('ascii').split(',')
        if len(parts)!=7 or parts[0]!='M3D1':
            return None
        values=tuple(float(x) for x in parts[1:])
        if not all(math.isfinite(x) and abs(x)<=1.0001 for x in values):
            return None
        return values
    except (UnicodeError,ValueError):
        return None

def parse_home_packet(data):
    # A unique token per button press lets the sender retry without redoing HOME.
    prefix = b'M3DHOME1,'
    if not data.startswith(prefix) or len(data) != len(prefix) + 32:
        return None
    token = data[len(prefix):]
    if not all(c in b'0123456789abcdef' for c in token):
        return None
    return token.decode('ascii')

class Receiver:
    """Socket worker. Only fireCustomEvent is called off the Fusion UI thread."""
    def __init__(self, app):
        self.app=app
        self.sock=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
        try:
            self.sock.bind(('127.0.0.1',PORT))
            self.sock.settimeout(.1)
        except Exception:
            self.sock.close()
            raise
        self.lock=threading.Lock()
        self.stopping=threading.Event()
        self.pending=False
        self.latest=None
        self.home_pending={}
        self.home_inflight=set()
        self.home_results={}
        self.rx=0
        self.active=0
        self.fired=0
        self.handled=0
        self.moved=0
        self.state='CZEKA'
        self.error=''
        self.last_ack=0.0
        self.thread=threading.Thread(target=self.loop,name='DIY3D-UDP',daemon=True)

    def start(self):
        self.thread.start()

    def loop(self):
        while not self.stopping.is_set():
            try:
                raw,peer=self.sock.recvfrom(256)
            except socket.timeout:
                continue
            except OSError:
                break
            token=parse_home_packet(raw)
            v=parse_packet(raw) if token is None else None
            if v is None and token is None:
                continue
            fire=False
            response=None
            with self.lock:
                if token is not None:
                    key=(peer,token)
                    if key in self.home_results:
                        response=self.home_results[key]
                    elif key not in self.home_pending and key not in self.home_inflight:
                        if len(self.home_pending) < 8:
                            self.home_pending[key]=time.monotonic()
                    needs_event=bool(self.home_pending)
                else:
                    self.latest=(time.monotonic(),v)
                    self.rx+=1
                    moving=any(abs(x)>1e-6 for x in v)
                    if moving:
                        self.active+=1
                    needs_event=moving or bool(self.home_pending)
                if needs_event and not self.pending:
                    self.pending=True
                    fire=True
            if response is not None:
                try:
                    self.sock.sendto(response,peer)
                except OSError:
                    pass
            if fire and not self.stopping.is_set():
                try:
                    ok=self.app.fireCustomEvent(EVENT_ID,'')
                except Exception as exc:
                    self.report('BLAD_EVENT',str(exc))
                    ok=False
                with self.lock:
                    if ok:
                        self.fired+=1
                    else:
                        self.pending=False
                        if self.state!='BLAD_EVENT':
                            self.state='BLAD_EVENT'
                            self.error='fireCustomEvent zwrocil False'
            now=time.monotonic()
            if now-self.last_ack>=.25:
                self.last_ack=now
                with self.lock:
                    error=self.error.replace('|','/').replace('\r',' ').replace('\n',' ')[:180]
                    packet='M3DACK1|{}|{}|{}|{}|{}|{}|{}'.format(
                        self.rx,self.active,self.fired,self.handled,self.moved,self.state,error)
                try:
                    self.sock.sendto(packet.encode('utf-8'),peer)
                except OSError:
                    pass

    def report(self,state,error=''):
        with self.lock:
            self.state=state
            self.error=error

    def success(self):
        with self.lock:
            self.moved+=1
            self.state='OK'
            self.error=''

    def take(self):
        with self.lock:
            self.pending=False
            self.handled+=1
            homes=list(self.home_pending.items())
            self.home_inflight.update(self.home_pending)
            self.home_pending.clear()
            return self.latest,homes

    def finish_home(self,key,state,error=''):
        peer,token=key
        error=error.replace('|','/').replace('\r',' ').replace('\n',' ')[:180]
        packet='M3DHOMEACK1|{}|{}|{}'.format(token,state,error).encode('utf-8')
        with self.lock:
            self.home_inflight.discard(key)
            self.home_results[key]=packet
            while len(self.home_results)>64:
                del self.home_results[next(iter(self.home_results))]
        try:
            self.sock.sendto(packet,peer)
        except OSError:
            pass

    def close(self):
        self.stopping.set()
        try:
            self.sock.close()
        except OSError:
            pass
        if self.thread.is_alive():
            self.thread.join(timeout=.5)

def coords(obj):
    return (obj.x,obj.y,obj.z)

def move_view(values,dt,verify=False):
    viewport=_app.activeViewport
    if viewport is None:
        raise RuntimeError('Brak aktywnego widoku Fusion')
    cam=viewport.camera
    if cam is None:
        raise RuntimeError('Brak kamery')
    old_eye=coords(cam.eye)
    old_target=coords(cam.target)
    old_up=coords(cam.upVector)
    ext=None
    angle=.6
    legacy_radius=None
    translating=any(abs(x)>1e-6 for x in values[3:])
    ortho=False
    if translating:
        ortho=cam.cameraType==adsk.core.CameraTypes.OrthographicCameraType
        if ortho:
            try:
                success,w,h=cam.getExtents()
                if not success or min(w,h)<=0:
                    raise RuntimeError('getExtents returned invalid value')
                ext=(w,h)
            except Exception:
                # Compatibility fallback for installations where getExtents fails.
                legacy_radius=float(cam.viewExtents)
                if legacy_radius<=0:
                    raise RuntimeError('Nieprawidlowy rozmiar widoku')
                ext=(2*legacy_radius,2*legacy_radius)
        else:
            angle=float(cam.perspectiveAngle)
    eye,target,up,new_ext=camera_step(old_eye,old_target,old_up,values,dt,ext,angle)
    cam.isSmoothTransition=False
    cam.isFitView=False
    if abs(values[3])>1e-6 or abs(values[4])>1e-6:
        cam.target=adsk.core.Point3D.create(*target)
    cam.eye=adsk.core.Point3D.create(*eye)
    cam.upVector=adsk.core.Vector3D.create(*up)
    if new_ext is not None and abs(values[5])>1e-6:
        if legacy_radius is not None:
            cam.viewExtents=new_ext[1]/2
        elif not cam.setExtents(*new_ext):
            raise RuntimeError('setExtents zwrocil False')
    viewport.camera=cam
    viewport.refresh()
    if verify:
        changed=viewport.camera
        change=norm(sub(coords(changed.eye),old_eye))+norm(sub(coords(changed.upVector),old_up))
        if change<1e-9:
            raise RuntimeError('Fusion nie zmienil odczytu kamery po przypisaniu')
    return True

def home_view():
    # Standard top-right isometric view (ViewCube orientation), with fit.
    # Preserve the selected camera type, change only the viewport.
    viewport=_app.activeViewport
    if viewport is None:
        raise RuntimeError('Brak aktywnego widoku Fusion')
    cam=viewport.camera
    if cam is None:
        raise RuntimeError('Brak kamery')
    cam.viewOrientation=adsk.core.ViewOrientations.IsoTopRightViewOrientation
    cam.isFitView=True
    cam.isSmoothTransition=False
    viewport.camera=cam
    viewport.refresh()

class CameraHandler(adsk.core.CustomEventHandler):
    def __init__(self):
        super().__init__()

    def notify(self,args):
        global _last_step,_last_error
        receiver=_receiver
        if receiver is None or receiver.stopping.is_set():
            return
        latest,homes=receiver.take()
        now=time.monotonic()
        if homes:
            # Always prioritize HOME over a queued motion frame. Do not apply a
            # stale command when the UI was blocked (e.g. modal dialog).
            _last_step=0.0
            fresh=[key for key,received in homes if now-received<=2.0]
            err=None
            if fresh:
                try:
                    home_view()
                    receiver.success()
                except Exception as exc:
                    err=type(exc).__name__+': '+str(exc)
                    receiver.report('BLAD_HOME',err)
            for key,received in homes:
                if key not in fresh:
                    receiver.finish_home(key,'ERR','Zadanie wygaslo')
                elif err is not None:
                    receiver.finish_home(key,'ERR',err)
                else:
                    receiver.finish_home(key,'OK')
            return
        if latest is None or now-latest[0]>STALE or not any(abs(x)>1e-6 for x in latest[1]):
            _last_step=0.0
            return
        gap=now-_last_step
        dt=.05 if _last_step==0.0 or gap>STALE else min(.08,max(.001,gap))
        _last_step=now
        try:
            move_view(latest[1],dt)
            receiver.success()
        except Exception as exc:
            receiver.report('BLAD_KAMERY',type(exc).__name__+': '+str(exc))
            if now-_last_error>3:
                _last_error=now
                try:
                    _app.log('DIY Manipulator: '+traceback.format_exc())
                except Exception:
                    pass

def stop(context):
    global _receiver,_event,_handler,_app,_last_step
    r=_receiver
    _receiver=None
    if r is not None:
        r.close()
    if _event is not None and _handler is not None:
        try:
            _event.remove(_handler)
        except Exception:
            pass
    if _app is not None and _event is not None:
        try:
            _app.unregisterCustomEvent(EVENT_ID)
        except Exception:
            pass
    _event=None
    _handler=None
    _app=None
    _last_step=0.0

def run(context):
    global _app,_event,_handler,_receiver,_last_step
    if _receiver is not None:
        return
    _app=adsk.core.Application.get()
    ui=_app.userInterface
    try:
        _receiver=Receiver(_app)
        _event=_app.registerCustomEvent(EVENT_ID)
        if _event is None:
            raise RuntimeError('Cannot register camera event.')
        _handler=CameraHandler()
        if not _event.add(_handler):
            raise RuntimeError('Cannot register camera event handler.')
        _last_step=0.0
        try:
            # One small, visible view-only rotation on startup, while on the UI thread.
            move_view((0.,1.,0.,0.,0.,0.),.08,verify=True)
            test='Test kamery: OK – widok powinien się lekko obrócić.'
            _receiver.report('TEST_OK')
        except Exception as exc:
            test='Test kamery: BŁĄD – '+type(exc).__name__+': '+str(exc)
            _receiver.report('BLAD_KAMERY',type(exc).__name__+': '+str(exc))
        _receiver.start()
        ui.messageBox('Manipulator Fusion V0.1.2\n'+test+'\n\n'
                      'W programie Live zaznacz Wysyłaj do Fusion 360. '
                      'Licznik diagnostyczny pokaże odbiór i aktualizacje kamery. HOME: widok izometryczny.')
    except Exception:
        msg=traceback.format_exc()
        stop(context)
        ui.messageBox('Nie udało się uruchomić Manipulator Fusion:\n'+msg)
