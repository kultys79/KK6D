# Manipulator 3D – diagnostyka ruchów V0.1.4
# Windows PowerShell 5.1, lokalny port COM, bez dodatkowych bibliotek i instalacji.
# Kompatybilny ze strumieniem CSV firmware Manipulator_Diag_V0.1.py.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:serial = $null
$script:buffer = ''
$script:index = 0
$script:stage = 'idle'
$script:watch = $null
$script:samples = [System.Collections.Generic.List[object]]::new()
$script:rows = [System.Collections.Generic.List[string]]::new()
$script:lastData = [DateTime]::MinValue
$script:good = 0
$script:inv = [Globalization.CultureInfo]::InvariantCulture

# Kolejność kierunków zgodna z istniejącą kalibracją.
$script:steps = @(
    @{id='RX_PLUS';desc='PRZECHYŁ OD SIEBIE: krawędź pokrętła od strony monitora niżej. Nie przesuwaj całego pokrętła.'},
    @{id='RX_MINUS';desc='PRZECHYŁ DO SIEBIE: krawędź pokrętła bliżej Ciebie niżej. Nie przesuwaj całego pokrętła.'},
    @{id='RY_PLUS';desc='PRZECHYŁ W PRAWO: prawa krawędź niżej. Nie przesuwaj całego pokrętła.'},
    @{id='RY_MINUS';desc='PRZECHYŁ W LEWO: lewa krawędź niżej. Nie przesuwaj całego pokrętła.'},
    @{id='TX_PLUS';desc='PRZESUNIĘCIE W PRAWO: trzymaj podstawę i przesuwaj całe pokrętło za dolną część w prawo. Bez przechyłu.'},
    @{id='TX_MINUS';desc='PRZESUNIĘCIE W LEWO: trzymaj podstawę i przesuwaj całe pokrętło za dolną część w lewo. Bez przechyłu.'},
    @{id='TY_PLUS';desc='PRZESUNIĘCIE OD SIEBIE: przesuń całe pokrętło do monitora. Bez przechyłu ani naciskania.'},
    @{id='TY_MINUS';desc='PRZESUNIĘCIE DO SIEBIE: przesuń całe pokrętło do siebie. Bez przechyłu ani naciskania.'}
)
$form = [Windows.Forms.Form]::new()
$form.Text = 'Manipulator 3D | Diagnostyka ruchów V0.1.4'
$form.ClientSize = [Drawing.Size]::new(740, 553)
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.BackColor = [Drawing.Color]::FromArgb(245,247,249)
$form.Font = [Drawing.Font]::new('Segoe UI', 10)
function Add-Label([string]$txt, [int]$x, [int]$y, [int]$w, [int]$h, [bool]$bold=$false) {
    $l = [Windows.Forms.Label]::new()
    $l.Text=$txt; $l.Location=[Drawing.Point]::new($x,$y); $l.Size=[Drawing.Size]::new($w,$h)
    if($bold){ $l.Font=[Drawing.Font]::new('Segoe UI',12,[Drawing.FontStyle]::Bold) }
    $form.Controls.Add($l)
    return $l
}
function Add-Button([string]$txt,[int]$x,[int]$y,[int]$w,[int]$h) {
    $b=[Windows.Forms.Button]::new()
    $b.Text=$txt; $b.Location=[Drawing.Point]::new($x,$y); $b.Size=[Drawing.Size]::new($w,$h)
    $form.Controls.Add($b)
    return $b
}
$null=Add-Label 'Port COM' 18 19 95 27 $true
$combo=[Windows.Forms.ComboBox]::new()
$combo.DropDownStyle='DropDownList'
$combo.Location=[Drawing.Point]::new(115,17)
$combo.Size=[Drawing.Size]::new(126,30)
$form.Controls.Add($combo)
$refresh=Add-Button 'Odśwież' 254 15 100 32
$connect=Add-Button 'Połącz' 365 15 118 32
$status=Add-Label 'Rozłączony' 496 20 229 32 $false

$group=[Windows.Forms.GroupBox]::new()
$group.Text='Odczyty pola na żywo (mT)'
$group.Location=[Drawing.Point]::new(18,62); $group.Size=[Drawing.Size]::new(704,139)
$form.Controls.Add($group)
$live=[Windows.Forms.Label]::new()
$live.Location=[Drawing.Point]::new(15,26);$live.Size=[Drawing.Size]::new(674,105)
$live.Font=[Drawing.Font]::new('Consolas',13)
$live.Text="               X         Y         Z`r`nCzujnik 1      --        --        --`r`nCzujnik 2      --        --        --`r`nCzujnik 3      --        --        --"
$group.Controls.Add($live)

$null=Add-Label 'Osiem ruchów: przechyły i przesunięcia poziome' 21 211 700 28 $true
$stepLabel=Add-Label 'Krok 1 / 8' 21 245 700 27 $true
$instruction=Add-Label '' 21 276 698 79 $false
$hint=Add-Label 'START przy puszczonym pokrętle. Dwa powolne ruchy, po każdym powrót do środka. Po puszczeniu kliknij STOP.' 21 359 700 65 $true
$capture=Add-Button 'START zapisu' 21 430 190 44
$saveBtn=Add-Button 'Zapisz wyniki CSV' 222 430 203 44
$reset=Add-Button 'Od nowa' 436 430 128 44
$close=Add-Button 'Zamknij' 575 430 147 44
$result=Add-Label 'Połącz się z Pico. Wcześniej zamknij Live i PuTTY.' 21 484 700 63 $false
$capture.Enabled=$false
$saveBtn.Enabled=$false

function Show-Step {
    $capture.Text='START zapisu'
    if($script:index -ge $script:steps.Count){
        $stepLabel.Text='Gotowe – osiem ruchów zapisanych'
        $instruction.Text='Zapisz wyniki CSV i prześlij plik do ChatGPT.'
        $capture.Enabled=$false
    } else {
        $stepLabel.Text='Krok '+($script:index+1).ToString()+' / '+$script:steps.Count.ToString()+' – '+$script:steps[$script:index].id
        $instruction.Text=$script:steps[$script:index].desc
        if($script:steps[$script:index].id -match '^T[XYZ]_'){$instruction.Text += ' Jeśli ruch nie jest możliwy, nie forsuj go.'}
        $capture.Enabled=($null -ne $script:serial -and $script:serial.IsOpen)
    }
}
function Find-Ports {
    $last=$combo.SelectedItem
    $combo.Items.Clear()
    foreach($p in ([IO.Ports.SerialPort]::GetPortNames() | Sort-Object)){
        [void]$combo.Items.Add($p)
    }
    if($null -ne $last -and $combo.Items.Contains($last)){$combo.SelectedItem=$last}
    elseif($combo.Items.Count -gt 0){$combo.SelectedIndex=0}
}
function Disconnect {
    $script:stage='idle'
    $reset.Enabled=$true
    $saveBtn.Enabled=($script:rows.Count -gt 0)
    if($null -ne $script:serial){
        try{$script:serial.Close()}catch{}
        try{$script:serial.Dispose()}catch{}
        $script:serial=$null
    }
    $connect.Text='Połącz';$status.Text='Rozłączony';$capture.Text='START zapisu'
    $combo.Enabled=$true;$refresh.Enabled=$true
    $capture.Enabled=$false
}
function Parse-Line([string]$line) {
    # Ten fields: firmware timestamp plus nine magnetic field components.
    $f=$line.Trim().Split(',')
    if($f.Count -ne 10){return $null}
    [long]$ms=0
    if(-not [long]::TryParse($f[0],[ref]$ms)){return $null}
    $vec=[double[]]::new(9)
    for($i=0;$i -lt 9;$i++){
        [double]$v=0
        if(-not [double]::TryParse($f[$i+1],[Globalization.NumberStyles]::Float,$script:inv,[ref]$v)){return $null}
        if([double]::IsNaN($v) -or [double]::IsInfinity($v)){return $null}
        $vec[$i]=$v
    }
    return [PSCustomObject]@{Values=$vec;Line=$line.Trim();Ms=$ms}
}
function Format-LiveReadings([double[]]$values) {
    if($null -eq $values -or $values.Length -ne 9){throw 'Oczekiwano dokładnie 9 wartości pola.'}
    $display = [System.Collections.Generic.List[string]]::new()
    $display.Add('                   X          Y          Z')
    for($sensor=0;$sensor -lt 3;$sensor++){
        $line='Czujnik '+($sensor+1).ToString()
        for($axis=0;$axis -lt 3;$axis++){
            $value=[double]$values[3*$sensor+$axis]
            $line+=' '+$value.ToString('0.000',$script:inv).PadLeft(10)
        }
        $display.Add($line)
    }
    return [string]::Join([Environment]::NewLine,$display.ToArray())
}
# Test przywieszonego odczytu. Dokładnie ten sam wektor przez >=15
# kolejnych próbek oraz równoczesna zmiana innego czujnika >=0,5 mT.
function Get-FrozenSensor($items){
    for($sensor=0;$sensor -lt 3;$sensor++){
        $j=3*$sensor
        $first=0
        $otherMoved=$false
        for($i=1;$i -lt $items.Count;$i++){
            $same=$true
            for($k=0;$k -lt 3;$k++){
                if($items[$i].Values[$j+$k] -ne $items[$first].Values[$j+$k]){$same=$false;break}
            }
            if(-not $same){$first=$i;$otherMoved=$false;continue}
            for($b=0;$b -lt 9;$b++){
                if($b -ge $j -and $b -lt ($j+3)){continue}
                if([Math]::Abs($items[$i].Values[$b]-$items[$first].Values[$b]) -ge .5){$otherMoved=$true;break}
            }
            if(($i-$first+1) -ge 15 -and $otherMoved){return ($sensor+1)}
        }
    }
    return 0
}

function Finish-Pose {
    $script:stage='idle'
    $saveBtn.Enabled=($script:rows.Count -gt 0)
    $n=$script:samples.Count
    if(([DateTime]::Now-$script:lastData).TotalSeconds -gt 2){
        $result.Text='Brak aktualnych odczytów Pico. Powtórz tylko ten krok po odzyskaniu połączenia.'
        Show-Step
        return
    }
    if($n -lt 30){
        $result.Text='Za mało danych ('+$n+' próbek). Powtórz ten krok nieco wolniej.'
        Show-Step
        return
    }
    $frozen=Get-FrozenSensor $script:samples
    if($frozen -gt 0){
        $result.Text='Podejrzenie zatrzymania S'+$frozen+' (CH'+($frozen-1)+'). Rozłącz port, zrestartuj Pico, powtórz TYLKO ten krok. Poprzednie wyniki zachowane.'
        Show-Step
        return
    }
    $id=$script:steps[$script:index].id
    foreach($sample in $script:samples){
        $script:rows.Add($id+','+'MANUAL'+','+$sample.Elapsed.ToString($script:inv)+','+$sample.Line)
    }
    $result.Text=$id+': zapisano '+$n+' surowych próbek i ich czas.'
    $script:index++
    $saveBtn.Enabled=$true
    Show-Step
}

$timer=[Windows.Forms.Timer]::new()
$timer.Interval=50
$timer.Add_Tick({
    if($null -eq $script:serial -or -not $script:serial.IsOpen){return}
    try {
        $script:buffer+=$script:serial.ReadExisting()
        $lines=$script:buffer -split "`n"
        if($lines.Count -gt 1){
            $script:buffer=$lines[-1]
            for($i=0;$i -lt ($lines.Count - 1);$i++){
                $p=Parse-Line $lines[$i]
                if($null -eq $p){continue}
                $v=[double[]]$p.Values
                $script:good++
                $script:lastData=[DateTime]::Now
                # PowerShell can pass a typed double[] as one format argument.
                # Format each scalar rather than relying on array expansion.
                $live.Text = Format-LiveReadings -values $v
                if($script:stage -eq 'capture'){
                    $sample=[PSCustomObject]@{Values=$v;Line=$p.Line;Elapsed=[int]($script:watch.Elapsed.TotalMilliseconds)}
                    $script:samples.Add($sample)
                }
            }
        }
        if($script:buffer.Length -gt 8192){$script:buffer=''}
        if(([DateTime]::Now-$script:lastData).TotalSeconds -gt 2){
            $status.Text='Oczekiwanie na dane...'
        } else {
            $status.Text="Dane OK · $($script:good)"
        }
        if($script:stage -eq 'capture'){
            $result.Text='ZAPIS TRWA · '+$script:watch.Elapsed.TotalSeconds.ToString('0.0',$script:inv)+' s · '+$script:samples.Count+' próbek. Bez limitu czasu.'
        }
    } catch {
        $msg=$_.Exception.Message
        $where=$_.InvocationInfo.ScriptLineNumber
        Disconnect
        $reset.Enabled=$true
        $result.Text="Błąd programu/portu (linia ${where}): $msg"
    }
})
$refresh.Add_Click({Find-Ports})
$connect.Add_Click({
    if($null -ne $script:serial -and $script:serial.IsOpen){
        Disconnect; $reset.Enabled=$true; return
    }
    if($null -eq $combo.SelectedItem){$result.Text='Wybierz port COM Pico.';return}
    try{
        $script:serial=[IO.Ports.SerialPort]::new([string]$combo.SelectedItem,115200,[IO.Ports.Parity]::None,8,[IO.Ports.StopBits]::One)
        $script:serial.DtrEnable=$true
        $script:serial.RtsEnable=$true
        $script:serial.ReadTimeout=100
        $script:serial.Open()
        $script:buffer=''
        $script:lastData=[DateTime]::MinValue
        $script:good=0
        $combo.Enabled=$false;$refresh.Enabled=$false;$connect.Text='Rozłącz'
        $status.Text='Oczekiwanie na dane...'
        $result.Text='Połączono. Przeczytaj opis ruchu i puść pokrętło.'
        Show-Step
    } catch{
        $result.Text="Nie udało się otworzyć portu: $($_.Exception.Message). Zamknij PuTTY."
        Disconnect
    }
})
$capture.Add_Click({
    if($script:stage -eq 'capture'){
        Finish-Pose
        $reset.Enabled=$true
        if($script:index -ge $script:steps.Count){$hint.Text='Gotowe! Kliknij Zapisz wyniki CSV.'}
        else{$hint.Text='START przy puszczonym pokrętle. Dwa powolne ruchy, po każdym powrót do środka. Po puszczeniu kliknij STOP.'}
        return
    }
    if(($null -eq $script:serial) -or (-not $script:serial.IsOpen) -or (([DateTime]::Now-$script:lastData).TotalSeconds -gt 2)){
        $result.Text='Najpierw poczekaj na poprawne odczyty wszystkich trzech czujników.';return
    }
    $reset.Enabled=$false;$saveBtn.Enabled=$false
    $script:samples.Clear()
    $script:watch=[Diagnostics.Stopwatch]::StartNew()
    $script:stage='capture'
    $capture.Text='STOP zapisu'
    $hint.Text='Bez pośpiechu: poczekaj chwilę, wykonaj dwa powolne ruchy z powrotem do środka, puść pokrętło i kliknij STOP.'
    $result.Text='ZAPIS TRWA. Nie ma limitu czasu.'
})
$saveBtn.Add_Click({
    if($script:rows.Count -eq 0){return}
    $dlg=[Windows.Forms.SaveFileDialog]::new()
    $dlg.Filter='Plik danych CSV (*.csv)|*.csv'
    $dlg.FileName='ruchy_manipulatora_V04_manual_'+(Get-Date -Format 'yyyyMMdd_HHmmss')+'.csv'
    $dlg.InitialDirectory=[Environment]::GetFolderPath('Desktop')
    if($dlg.ShowDialog() -eq [Windows.Forms.DialogResult]::OK){
        try{
            $header='pose,phase,elapsed_ms,ms,S1_X_mT,S1_Y_mT,S1_Z_mT,S2_X_mT,S2_Y_mT,S2_Z_mT,S3_X_mT,S3_Y_mT,S3_Z_mT'
            $all=[string[]](@($header)+$script:rows.ToArray())
            [IO.File]::WriteAllLines($dlg.FileName,$all,[Text.UTF8Encoding]::new($false))
            $result.Text="Zapisano $($script:rows.Count) próbek do $($dlg.FileName)"
        }catch{$result.Text="Nie udało się zapisać wyników: $($_.Exception.Message)"}
    }
    $dlg.Dispose()
})
$reset.Add_Click({
    if($script:rows.Count -gt 0){
        $answer=[Windows.Forms.MessageBox]::Show('Usunąć dotychczasowe pomiary z pamięci programu i rozpocząć od zera?','Pomiar od nowa',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question)
        if($answer -ne [Windows.Forms.DialogResult]::Yes){return}
    }
    $script:stage='idle';$script:rows.Clear();$script:index=0
    $saveBtn.Enabled=$false
    Show-Step
    $result.Text='Rozpocznij od pozycji neutralnej.'
})
$close.Add_Click({$form.Close()})
$form.Add_FormClosed({$timer.Stop();Disconnect})
Find-Ports
Show-Step
$timer.Start()
[void]$form.ShowDialog()
