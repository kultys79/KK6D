# KK6D Live V0.5.1 – EN / PL
# Windows PowerShell 5.1, bez instalowania pakietów.
# KK6D reference calibration; Pico button and sensor CSV support.
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:model=Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'kalibracja.json') | ConvertFrom-Json
$script:inv=[Globalization.CultureInfo]::InvariantCulture
$script:port=$null
$script:buf=''
$script:last=[DateTime]::MinValue
$script:baseline=$null
$script:ema=$null
$script:u=[double[]]::new(6)
$script:zeroing=$false
$script:zeroWatch=$null
$script:zeroSamples=[System.Collections.Generic.List[object]]::new()
$script:angles=[double[]]@(0.32,0.42,0.0)
$script:pan=[double[]]@(0.0,0.0)
$script:zoomLog=0.0
$script:clock=[Diagnostics.Stopwatch]::StartNew()
$script:prevTime=0.0
$script:udp=$null
$script:buttonMask=$null
$script:buttonAt=[DateTime]::MinValue
$script:f1Armed=$false
$script:f1Due=[DateTime]::MinValue
$script:homeToken=$null
$script:homeSince=[DateTime]::MinValue
$script:homeLastSend=[DateTime]::MinValue
$script:ackAt=[DateTime]::MinValue
$script:udpTarget=[Net.IPEndPoint]::new([Net.IPAddress]::Loopback,39221)

function Read-Sample([string]$line) {
    $f=$line.Trim().Split(',')
    if($f.Count -ne 10){return $null}
    [long]$ms=0
    if(-not [long]::TryParse($f[0],[ref]$ms)){return $null}
    $v=[double[]]::new(9)
    for($i=0;$i -lt 9;$i++){
        [double]$q=0
        if(-not [double]::TryParse($f[$i+1],[Globalization.NumberStyles]::Float,$script:inv,[ref]$q)){return $null}
        if([double]::IsNaN($q) -or [double]::IsInfinity($q)){return $null}
        $v[$i]=$q
    }
    return [PSCustomObject]@{Values=$v}
}
function Decode-Field([double[]]$values) {
    $delta=[double[]]::new(9);[double]$best=0
    for($i=0;$i -lt 9;$i++){
        $delta[$i]=$values[$i]-$script:baseline[$i]
        $best+=$delta[$i]*$delta[$i]
    }
    $answer=[double[]]::new(6)
    [double]$bestResidual=$best
    [double]$energy=$best
    [double]$penalty=[double]$script:model.complexity_penalty+[double]$script:model.relative_penalty*$best
    foreach($m in $script:model.models){
        $k=[int]$m.dimension
        $c=[double[]]::new($k)
        $valid=$true
        for($i=0;$i -lt $k;$i++){
            [double]$d=0
            for($j=0;$j -lt 9;$j++){$d+=([double]$m.inverse[$i][$j])*$delta[$j]}
            if($d -lt -0.000001){$valid=$false;break}
            $c[$i]=[Math]::Max(0.0,$d)
        }
        if(-not $valid){continue}
        [double]$err=0
        for($j=0;$j -lt 9;$j++){
            [double]$pred=0
            for($i=0;$i -lt $k;$i++){$pred+=([double]$m.forward[$j][$i])*$c[$i]}
            $diff=$delta[$j]-$pred
            $err+=$diff*$diff
        }
        $score=$err+$penalty*$k
        if([int]$m.sign[2] -ne 0){
            $score += [double]$script:model.rz_relative_guard * $energy
            # Additional margin only for new left-hand templates; v3 is unchanged.
            if($null -ne $m.extra_relative_penalty){
                $score += [double]$m.extra_relative_penalty * $energy
            }
        }
        if($score -lt $best){
            $best=$score;$bestResidual=$err
            $z=0
            for($a=0;$a -lt 6;$a++){
                $answer[$a]=0
                $sgn=[int]$m.sign[$a]
                if($sgn -ne 0){$answer[$a]=$sgn*$c[$z];$z++}
            }
        }
    }
    return [PSCustomObject]@{Axes=$answer;Residual=[Math]::Sqrt($bestResidual)}
}
function Deadzone([double]$v,[int]$axis) {
    $d=[double]$script:model.dead_zone[$axis]
    $full=[double]$script:model.full_scale[$axis]
    $mag=[Math]::Abs($v)
    if($mag -le $d){return 0.0}
    return [Math]::Sign($v)*[Math]::Min(1.0,($mag-$d)/($full-$d))
}

$script:localeTable=@{
    en=@{
        Title='KK6D Live V0.5.1'
        PortCom='COM port'
        Refresh='Refresh'
        Connect='Connect'
        Disconnect='Disconnect'
        Zero='Zero'
        Disconnected='Disconnected'
        DataOk='Data OK'
        WaitingData='Waiting for data...'
        Axes='Axis control'
        AxisInfo='Values in % of range (not degrees).'
        AxisRX='RX – tilt forward / back'
        AxisRY='RY – tilt left / right'
        AxisRZ='RZ – twist left / right'
        AxisTX='TX – shift left / right'
        AxisTY='TY – shift toward / away'
        AxisTZ='TZ – up / down (zoom)'
        ToFusion='To Fusion'
        TipRZ='RZ: send twist to Fusion. The preview stays active.'
        TipTZ='TZ: send zoom to Fusion. The preview stays active.'
        Dominant='Dominant axis only (optional)'
        RotationOnly='Rotation only (no pan or zoom)'
        ResidualEmpty='Model residual: —'
        Residual='Model residual: {0} mT'
        InitialHint='Close the previous app. Connect to Pico, release the knob and click Zero.'
        PreviewHint='Tilt / twist = rotate • shift = pan • press = zoom'
        ResetCube='Reset and center preview'
        SendFusion='Send to Fusion 360'
        FusionOff='Fusion: sending disabled.'
        FusionWaiting='Fusion: waiting for confirmation...'
        FusionOk='Fusion: data link OK.'
        FusionNoAck='Fusion: no acknowledgement from add-in V0.1.2.'
        FusionCheckAddin='Check that add-in V0.1.2 is running.'
        FusionEventError='Fusion event error: {0}'
        FusionCameraError='Fusion camera error: {0}'
        FusionHomeError='Fusion HOME error: {0}'
        FusionUnknownState='Fusion status: {0} {1}'
        FusionAckError='Acknowledgement read error: {0}'
        FusionSendError='Fusion send error. Enable sending again to retry.'
        Empty=''
        EnableButtons='Enable button functions'
        RotationLock='F2: rotation lock'
        TipButtons='Check the button indicators, then enable their functions.'
        TipLock='Disable RX, RY and RZ in the preview and Fusion. Pan and zoom remain active.'
        TipLanguage='Interface language (saved automatically).'
        LanguageSaveError='Language changed but could not be saved: {0}'
        HomeOk='HOME: Fusion isometric view restored and fitted.'
        HomeError='HOME: Fusion add-in error: {0}'
        HomeNoAck='HOME: no acknowledgement. Check Fusion add-in V0.1.2.'
        HomeWait='HOME: restoring isometric view in Fusion...'
        HomeLocal='HOME: preview centered. Fusion sending disabled.'
        SelectPort='Select the Pico COM port.'
        ConnectedHint='Release the knob, then click Zero. Keep the base still.'
        PortError='Could not open port: {0}. Close PuTTY.'
        WaitSensors='Wait for data from all three sensors.'
        Zeroing='Zero calibration: do not touch the knob for 2 seconds.'
        NotEnoughSamples='Too few valid samples. Click Zero again.'
        Ready='Ready. Move the knob. The cube should stop when released.'
        RuntimeError='Error (line {0}): {1}'
    }
    pl=@{
        Title='KK6D Live V0.5.1'
        PortCom='Port COM'
        Refresh='Odśwież'
        Connect='Połącz'
        Disconnect='Rozłącz'
        Zero='Wyzeruj'
        Disconnected='Rozłączony'
        DataOk='Dane OK'
        WaitingData='Oczekiwanie na dane...'
        Axes='Sterowanie osiami'
        AxisInfo='Wartości w % zakresu sterowania (nie w stopniach).'
        AxisRX='RX – przechył przód / tył'
        AxisRY='RY – przechył lewo / prawo'
        AxisRZ='RZ – skręt lewo / prawo'
        AxisTX='TX – przesunięcie lewo / prawo'
        AxisTY='TY – przesunięcie do siebie / od siebie'
        AxisTZ='TZ – góra / dół (zoom)'
        ToFusion='Do Fusion'
        TipRZ='RZ: zaznacz, aby wysyłać skręt do Fusion. Podgląd pozostaje aktywny.'
        TipTZ='TZ: zaznacz, aby wysyłać zoom do Fusion. Podgląd pozostaje aktywny.'
        Dominant='Tylko dominująca oś (opcjonalnie)'
        RotationOnly='Tylko obroty (bez przesunięć i zoomu)'
        ResidualEmpty='Pozostałość modelu: —'
        Residual='Pozostałość modelu: {0} mT'
        InitialHint='Zamknij poprzedni program. Połącz się z Pico, puść pokrętło i wyzeruj.'
        PreviewHint='Przechył / skręt = obrót • przesunięcie = ruch • nacisk = zoom'
        ResetCube='Wyprostuj i wycentruj'
        SendFusion='Wysyłaj do Fusion 360'
        FusionOff='Fusion: wysyłanie wyłączone.'
        FusionWaiting='Fusion: oczekiwanie na potwierdzenie...'
        FusionOk='Fusion: komunikacja OK.'
        FusionNoAck='Fusion: brak potwierdzenia dodatku V0.1.2.'
        FusionCheckAddin='Sprawdź, czy V0.1.2 jest uruchomiony.'
        FusionEventError='Błąd zdarzenia Fusion: {0}'
        FusionCameraError='Błąd kamery Fusion: {0}'
        FusionHomeError='Błąd HOME w Fusion: {0}'
        FusionUnknownState='Stan Fusion: {0} {1}'
        FusionAckError='Błąd odczytu potwierdzenia: {0}'
        FusionSendError='Błąd nadawania do Fusion. Zaznacz ponownie wysyłanie, aby spróbować.'
        Empty=''
        EnableButtons='Włącz funkcje przycisków'
        RotationLock='F2: blokada obrotów'
        TipButtons='Sprawdź wskaźniki przycisków, następnie włącz ich funkcje.'
        TipLock='Zatrzymuje RX, RY i RZ w kostce i Fusion. Przesunięcia oraz zoom pozostają aktywne.'
        TipLanguage='Język interfejsu (zapisywany automatycznie).'
        LanguageSaveError='Zmieniono język, ale nie udało się go zapisać: {0}'
        HomeOk='HOME: Fusion – widok izometryczny, model dopasowany.'
        HomeError='HOME: błąd dodatku Fusion: {0}'
        HomeNoAck='HOME: brak potwierdzenia. Sprawdź dodatek Fusion V0.1.2.'
        HomeWait='HOME: przywracanie widoku izometrycznego w Fusion...'
        HomeLocal='HOME: wycentrowano kostkę. Wysyłanie do Fusion wyłączone.'
        SelectPort='Wybierz port COM Pico.'
        ConnectedHint='Puść pokrętło, następnie kliknij Wyzeruj. Trzymaj podstawę nieruchomo.'
        PortError='Nie udało się otworzyć portu: {0}. Zamknij PuTTY.'
        WaitSensors='Poczekaj na dane z trzech czujników.'
        Zeroing='Kalibracja zera: nie dotykaj pokrętła przez 2 sekundy.'
        NotEnoughSamples='Za mało poprawnych próbek. Kliknij Wyzeruj ponownie.'
        Ready='Gotowe. Poruszaj pokrętłem. Po puszczeniu kostka powinna się zatrzymać.'
        RuntimeError='Błąd (linia {0}): {1}'
    }
}

# Language is per Windows user. No setting means English. No dependence on
# current system locale, and no effect on serial number parsing/formatting.
$script:language='en'
$script:languageFile=Join-Path $PSScriptRoot 'language.txt'
try{
    $localDir=[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if(-not [string]::IsNullOrWhiteSpace($localDir)){
        $script:languageFile=Join-Path (Join-Path $localDir 'KK6D') 'language.txt'
    }
    if([IO.File]::Exists($script:languageFile)){
        $stored=[IO.File]::ReadAllText($script:languageFile).Trim().ToLowerInvariant()
        if($stored -eq 'pl' -or $stored -eq 'en'){$script:language=$stored}
    }
}catch{}
$script:localizedControls=[System.Collections.Generic.List[object]]::new()
$script:localizedTips=[System.Collections.Generic.List[object]]::new()
function Get-LocalizedText([string]$key,[object[]]$formatArgs=@()){
    $template=$script:localeTable[$script:language][$key]
    if($null -eq $template){return $key}
    if($null -eq $formatArgs -or $formatArgs.Count -eq 0){return [string]$template}
    return [string]::Format($script:inv,[string]$template,[object[]]$formatArgs)
}
function Set-LocalizedText([object]$control,[string]$key,[object[]]$formatArgs=@()){
    # Store message key + arguments rather than translated text; can refresh
    # every label without altering connection, baseline, timers or key state.
    if($null -eq $control.Tag){
        $script:localizedControls.Add($control)
        $control.Tag=[PSCustomObject]@{Key=$key;Values=$formatArgs}
    }else{
        $control.Tag.Key=$key;$control.Tag.Values=$formatArgs
    }
    $newText=Get-LocalizedText $key $formatArgs
    if($control.Text -cne $newText){$control.Text=$newText}
}
function Add-LocalizedTip([object]$control,[string]$key){
    $script:localizedTips.Add([PSCustomObject]@{Control=$control;Key=$key})
    $sendTip.SetToolTip($control,(Get-LocalizedText $key))
}
function Refresh-Language {
    foreach($control in $script:localizedControls){
        $control.Text=Get-LocalizedText $control.Tag.Key $control.Tag.Values
    }
    foreach($tip in $script:localizedTips){
        $sendTip.SetToolTip($tip.Control,(Get-LocalizedText $tip.Key))
    }
}

$form=[Windows.Forms.Form]::new()
Set-LocalizedText $form 'Title'
$form.ClientSize=[Drawing.Size]::new(920,727)
$form.FormBorderStyle='FixedDialog';$form.MaximizeBox=$false;$form.StartPosition='CenterScreen'
$form.BackColor=[Drawing.Color]::FromArgb(245,247,249)
$form.Font=[Drawing.Font]::new('Segoe UI',10)
function Add-Label([string]$text,[int]$x,[int]$y,[int]$w,[int]$h,[bool]$bold=$false){
    $l=[Windows.Forms.Label]::new();$l.Text=$text;$l.Location=[Drawing.Point]::new($x,$y);$l.Size=[Drawing.Size]::new($w,$h)
    if($bold){$l.Font=[Drawing.Font]::new('Segoe UI',12,[Drawing.FontStyle]::Bold)}
    $form.Controls.Add($l);return $l
}
function Add-Button([string]$text,[int]$x,[int]$y,[int]$w,[int]$h){
    $b=[Windows.Forms.Button]::new();$b.Text=$text;$b.Location=[Drawing.Point]::new($x,$y);$b.Size=[Drawing.Size]::new($w,$h)
    $form.Controls.Add($b);return $b
}
$portHeading=Add-Label '' 18 20 100 30 $true;Set-LocalizedText $portHeading 'PortCom'
$combo=[Windows.Forms.ComboBox]::new();$combo.DropDownStyle='DropDownList';$combo.Location=[Drawing.Point]::new(115,17);$combo.Size=[Drawing.Size]::new(120,30);$form.Controls.Add($combo)
$refresh=Add-Button '' 245 15 85 34;Set-LocalizedText $refresh 'Refresh'
$connect=Add-Button '' 340 15 115 34;Set-LocalizedText $connect 'Connect'
$zeroBtn=Add-Button '' 465 15 110 34;Set-LocalizedText $zeroBtn 'Zero'
$status=Add-Label '' 590 21 183 30;Set-LocalizedText $status 'Disconnected'
$zeroBtn.Enabled=$false
$languageBox=[Windows.Forms.ComboBox]::new()
$languageBox.DropDownStyle='DropDownList';$languageBox.Location=[Drawing.Point]::new(781,17)
$languageBox.Size=[Drawing.Size]::new(119,30);$form.Controls.Add($languageBox)
[void]$languageBox.Items.Add('English');[void]$languageBox.Items.Add('Polski')
if($script:language -eq 'pl'){$languageBox.SelectedIndex=1}else{$languageBox.SelectedIndex=0}
$axesHeading=Add-Label '' 19 76 350 30 $true;Set-LocalizedText $axesHeading 'Axes'
$axesInfo=Add-Label '' 19 108 365 28;Set-LocalizedText $axesInfo 'AxisInfo'
$script:bars=@()
$colors=@([Drawing.Color]::FromArgb(30,119,180),[Drawing.Color]::FromArgb(15,139,112),[Drawing.Color]::FromArgb(190,116,46),[Drawing.Color]::FromArgb(101,121,160),[Drawing.Color]::FromArgb(101,121,160),[Drawing.Color]::FromArgb(101,121,160))
$axisLabels=@('AxisRX','AxisRY','AxisRZ','AxisTX','AxisTY','AxisTZ')
for($i=0;$i -lt 6;$i++){
    $yy=137+$i*56
    $labelWidth=355
    if($i -eq 2 -or $i -eq 5){$labelWidth=270}
    $axisHeading=Add-Label '' 20 $yy $labelWidth 24;Set-LocalizedText $axisHeading $axisLabels[$i]
    $val=Add-Label '0%' 296 ($yy+24) 77 30
    $val.TextAlign='MiddleRight'
    $track=[Windows.Forms.Panel]::new();$track.Location=[Drawing.Point]::new(20,($yy+27));$track.Size=[Drawing.Size]::new(270,20);$track.BackColor=[Drawing.Color]::FromArgb(218,225,230)
    $form.Controls.Add($track)
    $fill=[Windows.Forms.Panel]::new();$fill.BackColor=$colors[$i];$fill.Location=[Drawing.Point]::new(135,0);$fill.Size=[Drawing.Size]::new(0,20);$track.Controls.Add($fill)
    $mid=[Windows.Forms.Panel]::new();$mid.BackColor=[Drawing.Color]::FromArgb(75,85,99);$mid.Location=[Drawing.Point]::new(134,0);$mid.Size=[Drawing.Size]::new(2,20);$track.Controls.Add($mid);$mid.BringToFront()
    $script:bars+=,[PSCustomObject]@{Fill=$fill;Label=$val}
}
# These two checkboxes affect only the outgoing Fusion datagram.
# Diagnostic axis values and the local cube are not changed.
$rzSend=[Windows.Forms.CheckBox]::new()
Set-LocalizedText $rzSend 'ToFusion';$rzSend.Location=[Drawing.Point]::new(294,249)
$rzSend.Size=[Drawing.Size]::new(96,24);$rzSend.Checked=$true
$form.Controls.Add($rzSend)
$tzSend=[Windows.Forms.CheckBox]::new()
Set-LocalizedText $tzSend 'ToFusion';$tzSend.Location=[Drawing.Point]::new(294,417)
$tzSend.Size=[Drawing.Size]::new(96,24);$tzSend.Checked=$true
$form.Controls.Add($tzSend)
$sendTip=[Windows.Forms.ToolTip]::new()
Add-LocalizedTip $rzSend 'TipRZ'
Add-LocalizedTip $tzSend 'TipTZ'
$dominant=[Windows.Forms.CheckBox]::new();Set-LocalizedText $dominant 'Dominant';$dominant.Location=[Drawing.Point]::new(20,479);$dominant.Size=[Drawing.Size]::new(360,28);$form.Controls.Add($dominant)
$rotOnly=[Windows.Forms.CheckBox]::new();Set-LocalizedText $rotOnly 'RotationOnly';$rotOnly.Location=[Drawing.Point]::new(20,507);$rotOnly.Size=[Drawing.Size]::new(365,26);$form.Controls.Add($rotOnly)
$quality=Add-Label '' 20 539 360 24;Set-LocalizedText $quality 'ResidualEmpty'
$hint=Add-Label '' 20 650 884 30;Set-LocalizedText $hint 'InitialHint'

$canvas=[Windows.Forms.PictureBox]::new()
$canvas.Location=[Drawing.Point]::new(392,77);$canvas.Size=[Drawing.Size]::new(508,435)
$canvas.BackColor=[Drawing.Color]::FromArgb(26,35,47);$form.Controls.Add($canvas)
$previewHint=Add-Label '' 393 518 508 26;Set-LocalizedText $previewHint 'PreviewHint'
$resetCube=Add-Button '' 393 543 220 29;Set-LocalizedText $resetCube 'ResetCube'
$fusionSend=[Windows.Forms.CheckBox]::new();Set-LocalizedText $fusionSend 'SendFusion';$fusionSend.Location=[Drawing.Point]::new(635,543);$fusionSend.Size=[Drawing.Size]::new(265,24);$form.Controls.Add($fusionSend)
$fusionDiag=Add-Label '' 20 580 884 30;Set-LocalizedText $fusionDiag 'FusionOff'
$fusionErr=Add-Label '' 20 610 884 36;Set-LocalizedText $fusionErr 'Empty'
# Button diagnostics remain available even with actions disabled.
$script:buttonIndicators=@()
$names=@('F1','HOME','F2')
for($i=0;$i -lt 3;$i++){
    $label=Add-Label ($names[$i]+' (—)') (20+$i*88) 690 82 25
    $label.TextAlign='MiddleCenter'
    $label.BackColor=[Drawing.Color]::FromArgb(218,225,230)
    $script:buttonIndicators+=,$label
}
$buttonEnable=[Windows.Forms.CheckBox]::new()
Set-LocalizedText $buttonEnable 'EnableButtons';$buttonEnable.Location=[Drawing.Point]::new(295,688)
$buttonEnable.Size=[Drawing.Size]::new(265,30);$buttonEnable.Checked=$false
$form.Controls.Add($buttonEnable)
$lockRotation=[Windows.Forms.CheckBox]::new()
Set-LocalizedText $lockRotation 'RotationLock';$lockRotation.Location=[Drawing.Point]::new(570,688)
$lockRotation.Size=[Drawing.Size]::new(320,30)
$form.Controls.Add($lockRotation)
Add-LocalizedTip $buttonEnable 'TipButtons'
Add-LocalizedTip $lockRotation 'TipLock'
Add-LocalizedTip $languageBox 'TipLanguage'
$languageBox.Add_SelectedIndexChanged({
    if($languageBox.SelectedIndex -eq 1){$script:language='pl'}else{$script:language='en'}
    Refresh-Language
    try{
        $dir=[IO.Path]::GetDirectoryName($script:languageFile)
        [void][IO.Directory]::CreateDirectory($dir)
        [IO.File]::WriteAllText($script:languageFile,$script:language)
    }catch{Set-LocalizedText $hint 'LanguageSaveError' @($_.Exception.Message)}
})
$lockRotation.Add_CheckedChanged({
    if($lockRotation.Checked){$rotOnly.Checked=$false}
    $rotOnly.Enabled=-not $lockRotation.Checked
})
$buttonEnable.Add_CheckedChanged({
    $script:f1Armed=$false
    $script:f1Due=[DateTime]::MinValue
    if(-not $buttonEnable.Checked){$script:homeToken=$null}
})

function Read-FusionAck {
    if($null -eq $script:udp){return}
    try {
        # Nonblocking: only read datagrams already waiting in the socket.
        for($n=0;$n -lt 12 -and $script:udp.Available -gt 0;$n++){
            $peer=[Net.IPEndPoint]::new([Net.IPAddress]::Any,0)
            $bytes=$script:udp.Receive([ref]$peer)
            if($peer.Port -ne 39221 -or -not [Net.IPAddress]::IsLoopback($peer.Address)){continue}
            $fields=[Text.Encoding]::UTF8.GetString($bytes).Split('|')
            if($fields.Count -eq 4 -and $fields[0] -eq 'M3DHOMEACK1'){
                if($null -ne $script:homeToken -and $fields[1] -eq $script:homeToken){
                    $script:homeToken=$null
                    if($fields[2] -eq 'OK'){Set-LocalizedText $hint 'HomeOk'}
                    else{Set-LocalizedText $hint 'HomeError' @($fields[3])}
                }
                continue
            }
            if($fields.Count -ne 8 -or $fields[0] -ne 'M3DACK1'){continue}
            $script:ackAt=[DateTime]::Now
            Set-LocalizedText $fusionDiag 'FusionOk'
            switch($fields[6]){
                'OK' {Set-LocalizedText $fusionErr 'Empty'}
                'CZEKA' {Set-LocalizedText $fusionErr 'Empty'}
                'TEST_OK' {Set-LocalizedText $fusionErr 'Empty'}
                'BLAD_EVENT' {Set-LocalizedText $fusionErr 'FusionEventError' @($fields[7])}
                'BLAD_KAMERY' {Set-LocalizedText $fusionErr 'FusionCameraError' @($fields[7])}
                'BLAD_HOME' {Set-LocalizedText $fusionErr 'FusionHomeError' @($fields[7])}
                default {Set-LocalizedText $fusionErr 'FusionUnknownState' @($fields[6],$fields[7])}
            }
        }
    } catch {
        Set-LocalizedText $fusionErr 'FusionAckError' @($_.Exception.Message)
    }
}


function Send-Fusion([bool]$zero=$false){
    if(-not $fusionSend.Checked -and -not $zero){return}
    try {
        if($null -eq $script:udp){$script:udp=[Net.Sockets.UdpClient]::new()}
        # A HOME packet is idempotent and retransmitted until acknowledged.
        if(-not $zero -and $null -ne $script:homeToken){
            $time=[DateTime]::Now
            if(($time-$script:homeSince).TotalSeconds -gt 2.0){
                $script:homeToken=$null
                Set-LocalizedText $hint 'HomeNoAck'
            } elseif(($time-$script:homeLastSend).TotalMilliseconds -ge 150){
                $hb=[Text.Encoding]::ASCII.GetBytes('M3DHOME1,'+$script:homeToken)
                [void]$script:udp.Send($hb,$hb.Length,$script:udpTarget)
                $script:homeLastSend=$time
            }
        }
        $values=[double[]]::new(6)
        if(-not $zero -and $null -ne $script:baseline -and -not $script:zeroing -and (([DateTime]::Now-$script:last).TotalSeconds -le 0.50)){
            # Clone before masking: never alter diagnostics or the local cube.
            $values=[double[]]($script:u.Clone())
            # Direct manipulation: positive RX moves the top of the model away.
            $values[0]=-$values[0]
            if(-not $rzSend.Checked){$values[2]=0.0}
            if(-not $tzSend.Checked){$values[5]=0.0}
            if($lockRotation.Checked){for($k=0;$k -lt 3;$k++){$values[$k]=0.0}}
            if($null -ne $script:homeToken){$values=[double[]]::new(6)}
        }
        $parts=[System.Collections.Generic.List[string]]::new()
        $parts.Add('M3D1')
        foreach($value in $values){$parts.Add($value.ToString('0.0000',$script:inv))}
        $bytes=[Text.Encoding]::ASCII.GetBytes([string]::Join(',',$parts.ToArray()))
        [void]$script:udp.Send($bytes,$bytes.Length,$script:udpTarget)
        if($fusionSend.Checked){
            Read-FusionAck
            if(([DateTime]::Now-$script:ackAt).TotalSeconds -gt 1.5){
                Set-LocalizedText $fusionDiag 'FusionNoAck'
                Set-LocalizedText $fusionErr 'FusionCheckAddin'
            }
        }
    } catch {
        if($null -ne $script:udp){try{$script:udp.Close()}catch{};$script:udp=$null}
        $fusionSend.Checked=$false
        Set-LocalizedText $hint 'FusionSendError'
    }
}
$fusionSend.Add_CheckedChanged({
    if(-not $fusionSend.Checked){
        $script:homeToken=$null
        if($null -ne $script:udp){Send-Fusion -zero $true}
        Set-LocalizedText $fusionDiag 'FusionOff'
        Set-LocalizedText $fusionErr 'Empty'
    }else{
        $script:ackAt=[DateTime]::MinValue
        Set-LocalizedText $fusionDiag 'FusionWaiting'
        Set-LocalizedText $fusionErr 'Empty'
    }
})

$script:vertices=@(
    @{X=-1;Y=-1;Z=-1},@{X=1;Y=-1;Z=-1},@{X=1;Y=1;Z=-1},@{X=-1;Y=1;Z=-1},
    @{X=-1;Y=-1;Z=1},@{X=1;Y=-1;Z=1},@{X=1;Y=1;Z=1},@{X=-1;Y=1;Z=1}
)
$script:faces=@(
    @{Ids=@(0,1,2,3);Color=[Drawing.Color]::FromArgb(118,155,192)},
    @{Ids=@(4,5,6,7);Color=[Drawing.Color]::FromArgb(63,143,190)},
    @{Ids=@(0,4,7,3);Color=[Drawing.Color]::FromArgb(70,167,150)},
    @{Ids=@(1,5,6,2);Color=[Drawing.Color]::FromArgb(107,128,171)},
    @{Ids=@(0,1,5,4);Color=[Drawing.Color]::FromArgb(223,176,91)},
    @{Ids=@(3,2,6,7);Color=[Drawing.Color]::FromArgb(74,114,148)}
)
$canvas.Add_Paint({
    param($sender,$e)
    # Simple perspective visualization, independent of calibration or serial connection.
    try{
        $g=$e.Graphics
        $g.SmoothingMode=[Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $cx=[Math]::Cos($script:angles[0]);$sx=[Math]::Sin($script:angles[0])
        $cy=[Math]::Cos($script:angles[1]);$sy=[Math]::Sin($script:angles[1])
        $cz=[Math]::Cos($script:angles[2]);$sz=[Math]::Sin($script:angles[2])
        $pr=[Drawing.PointF[]]::new(8);$depth=[double[]]::new(8)
        for($i=0;$i -lt 8;$i++){
            $q=$script:vertices[$i];$x=[double]$q.X;$y=[double]$q.Y;$z=[double]$q.Z
            $y1=$y*$cx-$z*$sx;$z1=$y*$sx+$z*$cx
            $x2=$x*$cy+$z1*$sy;$z2=-$x*$sy+$z1*$cy
            $xx=$x2*$cz-$y1*$sz;$yy=$x2*$sz+$y1*$cz
            $depth[$i]=$z2
            $scale=470*[Math]::Exp($script:zoomLog)/(5.2-$z2)
            $pr[$i]=[Drawing.PointF]::new([single]($sender.ClientSize.Width/2+$script:pan[0]+$xx*$scale),[single]($sender.ClientSize.Height/2+$script:pan[1]-$yy*$scale))
        }
        $surface=@()
        foreach($f in $script:faces){
            $points=[Drawing.PointF[]]::new(4);[double]$dist=0
            for($i=0;$i -lt 4;$i++){$idx=$f.Ids[$i];$points[$i]=$pr[$idx];$dist+=$depth[$idx]}
            $surface+=,[PSCustomObject]@{Depth=$dist/4;Points=$points;Color=$f.Color}
        }
        $pen=[Drawing.Pen]::new([Drawing.Color]::FromArgb(220,233,245),1.6)
        foreach($f in ($surface | Sort-Object Depth)){
            $brush=[Drawing.SolidBrush]::new($f.Color)
            $g.FillPolygon($brush,$f.Points);$g.DrawPolygon($pen,$f.Points);$brush.Dispose()
        }
        $pen.Dispose()
    } catch {
        # Keep serial and bars functional if a graphics driver rejects drawing.
    }
})
function Show-Outputs {
    for($i=0;$i -lt 6;$i++){
        $v=[Math]::Max(-1.0,[Math]::Min(1.0,$script:u[$i]))
        $w=[int][Math]::Round(135*[Math]::Abs($v))
        $x=135;if($v -lt 0){$x=135-$w}
        $script:bars[$i].Fill.Left=$x;$script:bars[$i].Fill.Width=$w
        $script:bars[$i].Label.Text=([Math]::Round(100*$v)).ToString()+'%'
    }
}
function Find-Ports {
    $last=$combo.SelectedItem;$combo.Items.Clear()
    foreach($p in ([IO.Ports.SerialPort]::GetPortNames() | Sort-Object)){[void]$combo.Items.Add($p)}
    if($null -ne $last -and $combo.Items.Contains($last)){$combo.SelectedItem=$last}
    elseif($combo.Items.Count -gt 0){$combo.SelectedIndex=0}
}
function Stop-Port {
    if($null -ne $script:port){try{$script:port.Close()}catch{};try{$script:port.Dispose()}catch{};$script:port=$null}
    $script:zeroing=$false;$script:baseline=$null;$script:ema=$null;$script:u=[double[]]::new(6)
    Set-LocalizedText $connect 'Connect';Set-LocalizedText $status 'Disconnected';$combo.Enabled=$true;$refresh.Enabled=$true;$zeroBtn.Enabled=$false
    Set-LocalizedText $quality 'ResidualEmpty';Show-Outputs
    Reset-ButtonDiagnostics
    $lockRotation.Checked=$false
}
$refresh.Add_Click({Find-Ports})
$connect.Add_Click({
    if($null -ne $script:port -and $script:port.IsOpen){Stop-Port;return}
    if($null -eq $combo.SelectedItem){Set-LocalizedText $hint 'SelectPort';return}
    try{
        $script:port=[IO.Ports.SerialPort]::new([string]$combo.SelectedItem,115200,[IO.Ports.Parity]::None,8,[IO.Ports.StopBits]::One)
        $script:port.DtrEnable=$true;$script:port.RtsEnable=$true;$script:port.Open()
        $script:buf='';$script:last=[DateTime]::MinValue
        Reset-ButtonDiagnostics
        $combo.Enabled=$false;$refresh.Enabled=$false;Set-LocalizedText $connect 'Disconnect';Set-LocalizedText $status 'WaitingData'
        $zeroBtn.Enabled=$true
        Set-LocalizedText $hint 'ConnectedHint'
    }catch{
        $msg=$_.Exception.Message;Stop-Port
        Set-LocalizedText $hint 'PortError' @($msg)
    }
})
function Start-Zero {
    if($script:zeroing){return}
    if($null -eq $script:port -or -not $script:port.IsOpen){return}
    if(([DateTime]::Now-$script:last).TotalSeconds -gt 2){Set-LocalizedText $hint 'WaitSensors';return}
    $script:zeroSamples.Clear();$script:zeroing=$true;$script:zeroWatch=[Diagnostics.Stopwatch]::StartNew()
    $script:u=[double[]]::new(6);$zeroBtn.Enabled=$false;Set-LocalizedText $hint 'Zeroing'
    Show-Outputs
}
$zeroBtn.Add_Click({Start-Zero})
function Reset-Cube {
    $script:angles=[double[]]@(0.32,0.42,0.0);$script:pan=[double[]]@(0.0,0.0);$script:zoomLog=0.0;$canvas.Invalidate()
}
$resetCube.Add_Click({Reset-Cube})
function Request-Home {
    Reset-Cube
    if($fusionSend.Checked){
        $script:homeToken=[Guid]::NewGuid().ToString('N')
        $script:homeSince=[DateTime]::Now
        $script:homeLastSend=[DateTime]::MinValue
        Set-LocalizedText $hint 'HomeWait'
    }else{Set-LocalizedText $hint 'HomeLocal'}
}
function Show-Buttons {
    for($i=0;$i -lt 3;$i++){
        $l=$script:buttonIndicators[$i]
        $name=@('F1','HOME','F2')[$i]
        if($null -eq $script:buttonMask){
            $l.Text=$name+' (—)'
            $l.BackColor=[Drawing.Color]::FromArgb(218,225,230);$l.ForeColor=[Drawing.Color]::Black
        }else{
            $l.Text=$name
            if(($script:buttonMask -band (1 -shl $i)) -ne 0){
                $l.BackColor=[Drawing.Color]::FromArgb(15,139,112);$l.ForeColor=[Drawing.Color]::White
            }else{
                $l.BackColor=[Drawing.Color]::FromArgb(218,225,230);$l.ForeColor=[Drawing.Color]::Black
            }
        }
    }
}
function Reset-ButtonDiagnostics {
    $script:buttonMask=$null;$script:buttonAt=[DateTime]::MinValue
    $script:f1Armed=$false;$script:f1Due=[DateTime]::MinValue;$script:homeToken=$null
    Show-Buttons
}
function Read-ButtonLine([string]$line) {
    if($line.Trim() -match '^# BTN,([0-7])$'){$mask=[int]$Matches[1]}else{return $false}
    $script:buttonAt=[DateTime]::Now
    if($null -eq $script:buttonMask){
        # Initial snapshot/after reconnect: never activate a key held at startup.
        $script:buttonMask=$mask;Show-Buttons;return $true
    }
    $previous=[int]$script:buttonMask
    if($mask -eq $previous){return $true}
    $script:buttonMask=$mask
    for($i=0;$i -lt 3;$i++){
        $bit=1 -shl $i
        $was=($previous -band $bit) -ne 0
        $is=($mask -band $bit) -ne 0
        if($is -and -not $was){
            if($buttonEnable.Checked){
                switch($i){
                    0 {$script:f1Armed=$true;$script:f1Due=[DateTime]::MinValue}
                    1 {Request-Home}
                    2 {$lockRotation.Checked=-not $lockRotation.Checked}
                }
            }
        } elseif($i -eq 0 -and $was -and -not $is){
            if($script:f1Armed -and $buttonEnable.Checked){
                # Wait until the physical key is released and the base settles.
                $script:f1Due=[DateTime]::Now.AddMilliseconds(250)
            }
            $script:f1Armed=$false
        }
    }
    Show-Buttons
    return $true
}

$timer=[Windows.Forms.Timer]::new();$timer.Interval=50
$timer.Add_Tick({
    $now=$script:clock.Elapsed.TotalSeconds
    $dt=[Math]::Min(.1,[Math]::Max(0.0,$now-$script:prevTime));$script:prevTime=$now
    if($null -ne $script:port -and $script:port.IsOpen){
        try {
            $script:buf+=$script:port.ReadExisting()
            $lines=$script:buf -split "`n"
            $latest=$null
            if($lines.Count -gt 1){
                $script:buf=$lines[-1]
                for($i=0;$i -lt ($lines.Count-1);$i++){
                    if(Read-ButtonLine $lines[$i]){continue}
                    $p=Read-Sample $lines[$i]
                    if($null -eq $p){continue}
                    $script:last=[DateTime]::Now;$latest=$p
                    if($script:zeroing){$script:zeroSamples.Add($p)}
                }
            }
            if($script:buf.Length -gt 8192){$script:buf=''}
            $age=([DateTime]::Now-$script:last).TotalSeconds
            if($age -gt 0.6){$script:u=[double[]]::new(6);Set-LocalizedText $status 'WaitingData'}
            else{Set-LocalizedText $status 'DataOk'}
            if($null -ne $script:buttonMask -and (([DateTime]::Now-$script:buttonAt).TotalSeconds -gt 1.0)){
                # A stale link must not create release/press events.
                $script:buttonMask=$null;$script:f1Armed=$false;$script:f1Due=[DateTime]::MinValue
                Show-Buttons
            }
            if($script:f1Due -ne [DateTime]::MinValue -and [DateTime]::Now -ge $script:f1Due){
                $script:f1Due=[DateTime]::MinValue
                if($buttonEnable.Checked){Start-Zero}
            }
            if($script:zeroing){
                if($script:zeroWatch.Elapsed.TotalSeconds -ge 2){
                    $script:zeroing=$false;$zeroBtn.Enabled=$true
                    if($script:zeroSamples.Count -lt 12){
                        Set-LocalizedText $hint 'NotEnoughSamples'
                    } else {
                        $z=[double[]]::new(9)
                        foreach($sample in $script:zeroSamples){for($i=0;$i -lt 9;$i++){$z[$i]+=[double]$sample.Values[$i]}}
                        for($i=0;$i -lt 9;$i++){$z[$i]/=$script:zeroSamples.Count}
                        $script:baseline=$z;$script:ema=[double[]]($z.Clone())
                        $script:u=[double[]]::new(6)
                        Set-LocalizedText $hint 'Ready'
                    }
                }
            } elseif($null -ne $latest -and $null -ne $script:baseline){
                if($null -eq $script:ema){$script:ema=[double[]]($latest.Values.Clone())}
                for($i=0;$i -lt 9;$i++){$script:ema[$i]+=.48*([double]$latest.Values[$i]-$script:ema[$i])}
                $decoded=Decode-Field -values $script:ema
                for($i=0;$i -lt 6;$i++){$script:u[$i]=Deadzone ([double]$decoded.Axes[$i]) $i}
                if($rotOnly.Checked){for($i=3;$i -lt 6;$i++){$script:u[$i]=0.0}}
                if($dominant.Checked){
                    $j=0
                    for($i=1;$i -lt 6;$i++){if([Math]::Abs($script:u[$i]) -gt [Math]::Abs($script:u[$j])){$j=$i}}
                    for($i=0;$i -lt 6;$i++){if($i -ne $j){$script:u[$i]=0}}
                }
                Set-LocalizedText $quality 'Residual' @(([double]$decoded.Residual).ToString('0.00',$script:inv))
            }
        } catch {
            $msg=$_.Exception.Message;$ln=$_.InvocationInfo.ScriptLineNumber
            Stop-Port;Set-LocalizedText $hint 'RuntimeError' @($ln,$msg)
        }
    }
    # Normalize to calibrated command amplitudes. Rotation is rate, not absolute orientation.
    if(-not $lockRotation.Checked){
        $script:angles[0]=($script:angles[0]-1.5*$script:u[0]*$dt) % (2*[Math]::PI)
        $script:angles[1]=($script:angles[1]+1.5*$script:u[1]*$dt) % (2*[Math]::PI)
        $script:angles[2]=($script:angles[2]-1.5*$script:u[2]*$dt) % (2*[Math]::PI)
    }
    $script:pan[0]=[Math]::Max(-145.0,[Math]::Min(145.0,$script:pan[0]+145.0*$script:u[3]*$dt))
    $script:pan[1]=[Math]::Max(-110.0,[Math]::Min(110.0,$script:pan[1]-145.0*$script:u[4]*$dt))
    $script:zoomLog=[Math]::Max(-0.65,[Math]::Min(0.42,$script:zoomLog-0.85*$script:u[5]*$dt))
    Send-Fusion
    Show-Outputs;$canvas.Invalidate()
})
$form.Add_FormClosed({$timer.Stop();if($null -ne $script:udp){Send-Fusion -zero $true;try{$script:udp.Close()}catch{}};Stop-Port})
Find-Ports;Show-Outputs;$timer.Start()
[void]$form.ShowDialog()
