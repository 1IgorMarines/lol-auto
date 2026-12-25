# LoL Auto - interface para Auto Accept / Auto Ban / Auto Pick por rota
# Usa a API local do cliente (LCU). As opções ficam salvas em settings.json.

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

# O cliente usa certificado autoassinado em 127.0.0.1: ignorar validação só para isso
Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class LcuTrustAll : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; }
}
"@
[Net.ServicePointManager]::CertificatePolicy = New-Object LcuTrustAll
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$SettingsPath = Join-Path $PSScriptRoot 'settings.json'

# Rotas: chave da API -> nome na tela. "any" = sem rota (normal às cegas) e ban padrão
$Roles = [ordered]@{ top = 'Topo'; jungle = 'Selva'; middle = 'Meio'; bottom = 'Atirador'; utility = 'Suporte'; any = 'Geral' }

# Atenção: PowerShell não diferencia maiúsculas; nunca usar uma variável $s em funções (colide com $S)
$S = @{
    auth = $null; handled = @(); lastHover = 0; lastPhase = ''; map = @{}; rcSeen = $null
    busy = $false; waiting = $false; lastErr = ''; loading = $false; editRole = 'any'; curRole = ''; noPickMsg = ''
    cfg = $null; banTry = $null; pickTry = $null; player = $null
}

# ------------------------------------------------------------ LCU
function Read-SharedFile($path) {
    $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
    try { (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Close() }
}

function Get-LcuAuth {
    $proc = Get-CimInstance Win32_Process -Filter "Name='LeagueClientUx.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $proc) { return $null }
    $port = $null; $token = $null
    $cmd = [string]$proc.CommandLine
    if ($cmd -match '--app-port=(\d+)') { $port = $Matches[1] }
    if ($cmd -match '--remoting-auth-token=([\w-]+)') { $token = $Matches[1] }
    if (-not ($port -and $token)) {
        $dirs = @()
        if ($cmd -match '--install-directory=([^"]+?)(?:"|\s--|$)') { $dirs += $Matches[1].Trim() }
        if ($proc.ExecutablePath) { $dirs += (Split-Path $proc.ExecutablePath) }
        $dirs += 'C:\Riot Games\League of Legends'
        foreach ($d in $dirs) {
            $lf = Join-Path $d 'lockfile'
            if (Test-Path $lf) { $parts = (Read-SharedFile $lf).Split(':'); $port = $parts[2]; $token = $parts[3]; break }
        }
    }
    if (-not ($port -and $token)) { return $null }
    $b64 = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("riot:$token"))
    return @{ Base = "https://127.0.0.1:$port"; Headers = @{ Authorization = "Basic $b64" } }
}

function Invoke-Lcu($method, $path, $body = $null) {
    $p = @{ Uri = ($S.auth.Base + $path); Method = $method; Headers = $S.auth.Headers; TimeoutSec = 3 }
    if ($null -ne $body) { $p.Body = ($body | ConvertTo-Json -Compress); $p.ContentType = 'application/json' }
    Invoke-RestMethod @p
}

# Lista vinda da API desembrulhada (no PS 5.1 o array chega como um único objeto)
function Get-LcuIds($path) { $r = Invoke-Lcu 'GET' $path; foreach ($i in $r) { [int]$i } }

function Get-NameKey([string]$str) {
    if (-not $str) { return '' }
    $d = $str.Normalize([Text.NormalizationForm]::FormD)
    $d = -join ($d.ToCharArray() | Where-Object { [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne 'NonSpacingMark' })
    return ($d -replace '[^A-Za-z0-9]', '').ToLower()
}

function Find-Champ([string]$name) {
    $k = Get-NameKey $name
    if (-not $k) { return $null }
    return $S.map[$k]
}

# ------------------------------------------------------------ Configurações
function New-DefaultCfg {
    $c = @{ accept = $true; delay = 0; ban = $true; pick = $false; lock = $true; roles = @{}; sounds = @{ accept = 'beep'; ban = 'beep'; pick = 'beep'; alert = 'none' } }
    foreach ($r in $Roles.Keys) { $c.roles[$r] = @{ ban = ''; picks = @('', '', '') } }
    $c.roles.any.ban = 'Diana'
    return $c
}

function Load-Cfg {
    $c = New-DefaultCfg
    if (-not (Test-Path $SettingsPath)) { return $c }
    try { $o = Get-Content $SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $c }
    foreach ($k in 'accept', 'delay', 'ban', 'pick', 'lock') { if ($null -ne $o.$k) { $c[$k] = $o.$k } }
    foreach ($k in @($c.sounds.Keys)) { if ($o.sounds.$k) { $c.sounds[$k] = [string]$o.sounds.$k } }
    if ($o.roles) {
        foreach ($r in $Roles.Keys) {
            $ro = $o.roles.$r
            if ($ro) {
                $c.roles[$r].ban = [string]$ro.ban
                for ($i = 0; $i -lt 3; $i++) { $c.roles[$r].picks[$i] = [string]@($ro.picks)[$i] }
            }
        }
    }
    else {
        # Formato antigo (sem rotas): vira a configuração "Qualquer"
        if ($o.banChamp) { $c.roles.any.ban = [string]$o.banChamp }
        for ($i = 0; $i -lt 3; $i++) { $c.roles.any.picks[$i] = [string]@($o.picks)[$i] }
    }
    return $c
}

function Save-Cfg {
    if ($S.loading) { return }
    $c = $S.cfg
    $c.accept = $chkAccept.Checked; $c.delay = [int]$numDelay.Value
    $c.ban = $chkBan.Checked; $c.pick = $chkPick.Checked; $c.lock = $chkLock.Checked
    $rc = $c.roles[$S.editRole]
    $rc.ban = $cbBan.Text
    for ($i = 0; $i -lt 3; $i++) { $rc.picks[$i] = $cbPick[$i].Text }
    $c | ConvertTo-Json -Depth 5 | Set-Content -Path $SettingsPath -Encoding UTF8
}

# ------------------------------------------------------------ UI
function New-Ctl($type, $props, $parent) {
    $c = New-Object "Windows.Forms.$type"
    foreach ($k in $props.Keys) { $c.$k = $props[$k] }
    $parent.Controls.Add($c)
    return $c
}
function Pt($x, $y) { New-Object Drawing.Point($x, $y) }
function Sz($w, $h) { New-Object Drawing.Size($w, $h) }

$form = New-Object Windows.Forms.Form
$form.Text = 'LoL Auto'
$form.ClientSize = Sz 340 652
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object Drawing.Font('Segoe UI', 9)

$lblStatus = New-Ctl Label @{ Location = (Pt 10 8); Size = (Sz 320 22); Text = 'Aguardando o cliente do LoL...'; ForeColor = [Drawing.Color]::DarkOrange; Font = (New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)) } $form
$lblRole = New-Ctl Label @{ Location = (Pt 10 30); Size = (Sz 320 18); Text = 'Sua rota: -'; ForeColor = [Drawing.Color]::DimGray } $form

# Aceitar
$gAccept = New-Ctl GroupBox @{ Location = (Pt 10 52); Size = (Sz 320 55); Text = 'Aceitar fila' } $form
$chkAccept = New-Ctl CheckBox @{ Location = (Pt 12 22); Size = (Sz 90 22); Text = 'Ativado' } $gAccept
New-Ctl Label @{ Location = (Pt 150 25); Size = (Sz 80 20); Text = 'Atraso (s):' } $gAccept | Out-Null
$numDelay = New-Ctl NumericUpDown @{ Location = (Pt 230 22); Size = (Sz 70 22); Minimum = 0; Maximum = 8 } $gAccept

# Pick e ban por rota
$gRole = New-Ctl GroupBox @{ Location = (Pt 10 114); Size = (Sz 320 260); Text = 'Pick e ban por rota' } $form
$chkBan = New-Ctl CheckBox @{ Location = (Pt 12 22); Size = (Sz 85 22); Text = 'Auto ban' } $gRole
$chkPick = New-Ctl CheckBox @{ Location = (Pt 97 22); Size = (Sz 85 22); Text = 'Auto pick' } $gRole
$chkLock = New-Ctl CheckBox @{ Location = (Pt 182 22); Size = (Sz 130 22); Text = 'Confirmar sozinho' } $gRole

$rbRole = @{}
$x = 10
foreach ($r in $Roles.Keys) {
    $rb = New-Ctl RadioButton @{ Location = (Pt $x 52); Size = (Sz 50 26); Text = $Roles[$r]; Appearance = 'Button'; TextAlign = 'MiddleCenter'; Tag = $r; Font = (New-Object Drawing.Font('Segoe UI', 7.5)) } $gRole
    $rbRole[$r] = $rb
    $x += 50
}

New-Ctl Label @{ Location = (Pt 12 93); Size = (Sz 50 20); Text = 'Banir:' } $gRole | Out-Null
$cbBan = New-Ctl ComboBox @{ Location = (Pt 62 90); Size = (Sz 243 22); AutoCompleteMode = 'SuggestAppend'; AutoCompleteSource = 'ListItems' } $gRole
$cbPick = @()
for ($i = 0; $i -lt 3; $i++) {
    $y = 122 + $i * 28
    New-Ctl Label @{ Location = (Pt 12 ($y + 3)); Size = (Sz 50 20); Text = "Pick $($i + 1):" } $gRole | Out-Null
    $cbPick += New-Ctl ComboBox @{ Location = (Pt 62 $y); Size = (Sz 243 22); AutoCompleteMode = 'SuggestAppend'; AutoCompleteSource = 'ListItems' } $gRole
}
New-Ctl Label @{ Location = (Pt 12 208); Size = (Sz 300 46); ForeColor = [Drawing.Color]::DimGray; Font = (New-Object Drawing.Font('Segoe UI', 8));
    Text = "Clique numa rota para editar. Rota sem pick configurado = não escolhe nada. Ban vazio na rota usa o ban de 'Geral'. 'Geral' vale para filas sem rota." } $gRole | Out-Null

# Sons por evento
$SoundEvents = [ordered]@{ accept = 'Fila aceita'; ban = 'Ban feito'; pick = 'Pick feito'; alert = 'Precisa de você' }
$PickFile = 'Escolher arquivo...'
$SoundList = [ordered]@{ 'Bipe padrão' = 'beep'; 'Sem som' = 'none' }
$media = Join-Path $env:windir 'Media'
foreach ($p in @(@('Tada', 'tada.wav'), @('Sininhos', 'chimes.wav'), @('Ding', 'ding.wav'), @('Notificação', 'notify.wav'), @('Mensagem', 'Windows Notify Messaging.wav'),
        @('Alarme 1', 'Alarm01.wav'), @('Alarme 2', 'Alarm02.wav'), @('Alarme 3', 'Alarm03.wav'), @('Toque 1', 'Ring01.wav'), @('Toque 2', 'Ring02.wav'), @('Toque 3', 'Ring03.wav'))) {
    $full = Join-Path $media $p[1]
    if (Test-Path $full) { $SoundList[$p[0]] = $full }
}
$gSound = New-Ctl GroupBox @{ Location = (Pt 10 382); Size = (Sz 320 136); Text = 'Sons' } $form
$cbSound = @{}
$y = 20
foreach ($ev in $SoundEvents.Keys) {
    New-Ctl Label @{ Location = (Pt 12 ($y + 3)); Size = (Sz 98 20); Text = "$($SoundEvents[$ev]):" } $gSound | Out-Null
    $cbSound[$ev] = New-Ctl ComboBox @{ Location = (Pt 110 $y); Size = (Sz 135 22); DropDownStyle = 'DropDownList'; Tag = $ev } $gSound
    $bt = New-Ctl Button @{ Location = (Pt 250 ($y - 1)); Size = (Sz 55 24); Text = 'Ouvir'; Tag = $ev } $gSound
    $bt.Add_Click({ param($sender, $e) Play-Sound $sender.Tag })
    $y += 28
}

$txtLog = New-Ctl TextBox @{ Location = (Pt 10 526); Size = (Sz 320 118); Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; BackColor = [Drawing.Color]::White } $form

function Write-Log($msg) {
    $txtLog.AppendText(("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg) + "`r`n")
}

# ------------------------------------------------------------ Sons
function Play-Sound($ev) {
    $snd = [string]$S.cfg.sounds[$ev]
    $freq = @{ accept = 880; ban = 660; pick = 990; alert = 440 }[$ev]
    if ($snd -eq 'none') { return }
    # Um som com problema nunca pode atrapalhar o aceitar/banir
    try {
        if ($snd -eq 'beep' -or -not (Test-Path -LiteralPath $snd)) { [Console]::Beep($freq, 150); return }
        if ($S.player) { $S.player.Stop(); $S.player = $null }
        if ([IO.Path]::GetExtension($snd) -eq '.wav') {
            $S.player = New-Object Media.SoundPlayer($snd)
            $S.player.Play()
        }
        else {
            Add-Type -AssemblyName PresentationCore
            $S.player = New-Object Windows.Media.MediaPlayer
            $S.player.Open([Uri]$snd)
            $S.player.Play()
        }
    } catch { try { [Console]::Beep($freq, 150) } catch { } }
}

# Preenche a lista de sons de um evento e seleciona o que está salvo
function Show-Sound($ev) {
    $was = $S.loading; $S.loading = $true
    $cb = $cbSound[$ev]; $cur = [string]$S.cfg.sounds[$ev]
    $cb.Items.Clear(); $sel = $null
    foreach ($n in $SoundList.Keys) { [void]$cb.Items.Add($n); if ($SoundList[$n] -eq $cur) { $sel = $n } }
    if (-not $sel) { $sel = "Meu: $([IO.Path]::GetFileName($cur))"; [void]$cb.Items.Add($sel) }
    [void]$cb.Items.Add($PickFile)
    $cb.SelectedItem = $sel
    $S.loading = $was
}

function Set-Sound($ev) {
    if ($S.loading) { return }
    $sel = [string]$cbSound[$ev].SelectedItem
    if ($sel -eq $PickFile) {
        $dlg = New-Object Windows.Forms.OpenFileDialog
        $dlg.Filter = 'Áudio (*.wav;*.mp3)|*.wav;*.mp3'
        $dlg.Title = "Som para: $($SoundEvents[$ev])"
        if ($dlg.ShowDialog($form) -eq 'OK') { $S.cfg.sounds[$ev] = $dlg.FileName }
        Show-Sound $ev
    }
    elseif ($SoundList.Contains($sel)) { $S.cfg.sounds[$ev] = $SoundList[$sel] }
    Save-Cfg
}

# Mostra nos campos a configuração da rota escolhida
function Show-Role($r) {
    $S.loading = $true
    $S.editRole = $r
    $rbRole[$r].Checked = $true
    $rc = $S.cfg.roles[$r]
    $cbBan.Text = $rc.ban
    for ($i = 0; $i -lt 3; $i++) { $cbPick[$i].Text = $rc.picks[$i] }
    $S.loading = $false
}

function Fill-ChampLists {
    $raw = Invoke-Lcu 'GET' '/lol-game-data/assets/v1/champion-summary.json'
    $all = @(foreach ($c in $raw) { if ($c.id -gt 0) { $c } })
    $S.map = @{}
    foreach ($c in $all) { $S.map[(Get-NameKey $c.name)] = $c; $S.map[(Get-NameKey $c.alias)] = $c }
    $names = [object[]]@($all | ForEach-Object { $_.name } | Sort-Object)
    $S.loading = $true
    foreach ($cb in @($cbBan) + $cbPick) { $t = $cb.Text; $cb.Items.Clear(); $cb.Items.AddRange($names); $cb.Text = $t }
    $S.loading = $false
    # Ajusta nomes salvos para a grafia do cliente
    foreach ($r in @($S.cfg.roles.Keys)) {
        $rc = $S.cfg.roles[$r]
        $c = Find-Champ $rc.ban; if ($c) { $rc.ban = $c.name }
        for ($i = 0; $i -lt 3; $i++) { $c = Find-Champ $rc.picks[$i]; if ($c) { $rc.picks[$i] = $c.name } }
    }
    Show-Role $S.editRole
}

# ------------------------------------------------------------ Lógica
function Invoke-ChampSelect {
    $sess = Invoke-Lcu 'GET' '/lol-champ-select/v1/session'
    $me = $sess.localPlayerCellId

    # Rota atribuída (vazia em filas sem rota)
    $mine = @($sess.myTeam) | Where-Object { $_.cellId -eq $me } | Select-Object -First 1
    $pos = [string]$mine.assignedPosition
    $role = if ($pos -and $Roles.Contains($pos)) { $pos } else { 'any' }
    if ($role -ne $S.curRole) {
        $S.curRole = $role
        $lblRole.Text = "Sua rota: $($Roles[$role])"
        Write-Log "Sua rota: $($Roles[$role])"
        Show-Role $role
    }
    $rc = $S.cfg.roles[$role]

    $banAction = $null; $pickAction = $null
    $taken = @{}
    foreach ($group in $sess.actions) {
        foreach ($a in $group) {
            if ($a.completed -and $a.championId -gt 0) { $taken[[int]$a.championId] = $true }
            # Só anuncia ban/pick depois que o cliente mostra a ação como concluída
            if ($a.completed -and $a.actorCellId -eq $me) {
                if ($S.banTry -and $S.banTry.id -eq $a.id) {
                    if ([int]$a.championId -eq $S.banTry.champ) { Write-Log "$($S.banTry.name) BANIDO(A)!"; Play-Sound 'ban' }
                    $S.banTry = $null
                }
                if ($S.pickTry -and $S.pickTry.id -eq $a.id) {
                    if ([int]$a.championId -eq $S.pickTry.champ) { Write-Log "$($S.pickTry.name) CONFIRMADO(A)!"; Play-Sound 'pick' }
                    $S.pickTry = $null
                }
            }
            if ($a.actorCellId -ne $me -or $a.completed) { continue }
            if ($a.type -eq 'ban' -and $a.isInProgress) { $banAction = $a }
            if ($a.type -eq 'pick') { $pickAction = $a }
        }
    }
    foreach ($p in @($sess.theirTeam)) { if ($p.championId -gt 0) { $taken[[int]$p.championId] = $true } }
    $allyWants = @{}
    foreach ($p in @(@($sess.myTeam) | Where-Object { $_.cellId -ne $me })) {
        if ($p.championId -gt 0) { $allyWants[[int]$p.championId] = $true }
        if ($p.championPickIntent -gt 0) { $allyWants[[int]$p.championPickIntent] = $true }
    }

    # ---- BAN ----
    # Só bane na fase de ban de verdade (no planejamento a lista de banidos ainda vem vazia)
    $timerPhase = [string]$sess.timer.phase
    if ($banAction -and $chkBan.Checked -and $timerPhase -ne 'PLANNING' -and $S.handled -notcontains "ban$($banAction.id)") {
        $banName = if ($rc.ban) { $rc.ban } else { $S.cfg.roles.any.ban }
        $c = Find-Champ $banName
        if (-not $c) { Write-Log "Ban não configurado ou inválido: '$banName'"; Play-Sound 'alert'; $S.handled += "ban$($banAction.id)"; return }
        $id = [int]$c.id
        if ($allyWants[$id]) {
            Write-Log "Aliado quer jogar de $($c.name). Ban automático cancelado."; Play-Sound 'alert'
            $S.handled += "ban$($banAction.id)"; return
        }
        $bannable = @(Get-LcuIds '/lol-champ-select/v1/bannable-champion-ids')
        # Na ranqueada essa lista às vezes vem só [-1]; nesse caso confia no que já foi banido/escolhido
        $listOk = $bannable.Count -gt 5
        if (($listOk -and $bannable -notcontains $id) -or $taken[$id]) {
            Write-Log "$($c.name) já banido(a) ou indisponível. Bana manualmente."; Play-Sound 'alert'
            $S.handled += "ban$($banAction.id)"; return
        }
        # Repete a cada segundo até o cliente confirmar o ban
        if (-not $S.banTry -or $S.banTry.id -ne $banAction.id) { $S.banTry = @{ id = $banAction.id; count = 0 } }
        $S.banTry.champ = $id; $S.banTry.name = $c.name; $S.banTry.count++
        if ($S.banTry.count -eq 2) { Write-Log 'O cliente ainda não confirmou o ban, tentando de novo...' }
        if ($S.banTry.count -eq 6) { Write-Log 'Ban não confirmado. Bana manualmente se der.'; Play-Sound 'alert' }
        $path = "/lol-champ-select/v1/session/actions/$($banAction.id)"
        try {
            Invoke-Lcu 'PATCH' $path @{ championId = $id; completed = $true } | Out-Null
        }
        catch {
            # Plano B: marca o campeão e confirma em outra chamada
            Write-Log "Ban direto falhou ($($_.Exception.Message)), tentando outro jeito..."
            Invoke-Lcu 'PATCH' $path @{ championId = $id } | Out-Null
            Invoke-Lcu 'POST' "$path/complete" | Out-Null
        }
        return
    }

    # ---- PICK ----
    if (-not $chkPick.Checked -or -not $pickAction) { return }
    if ($S.handled -contains "pick$($pickAction.id)") { return }
    $champs = @($rc.picks | ForEach-Object { Find-Champ $_ } | Where-Object { $_ })
    if (-not $champs.Count) {
        if ($S.noPickMsg -ne $role) { Write-Log "Nenhum pick configurado para $($Roles[$role]). Escolha manualmente."; Play-Sound 'alert'; $S.noPickMsg = $role }
        return
    }

    $pickable = @(Get-LcuIds '/lol-champ-select/v1/pickable-champion-ids')
    $choice = $champs | Where-Object { $pickable -contains $_.id -and -not $taken[[int]$_.id] -and -not $allyWants[[int]$_.id] } | Select-Object -First 1
    if (-not $choice) {
        if ($S.lastHover -ne -1) { Write-Log 'Nenhum campeão da lista disponível. Escolha manualmente.'; Play-Sound 'alert'; $S.lastHover = -1 }
        return
    }

    if ($pickAction.isInProgress -and $chkLock.Checked) {
        $S.pickTry = @{ id = $pickAction.id; champ = [int]$choice.id; name = $choice.name }
        Invoke-Lcu 'PATCH' "/lol-champ-select/v1/session/actions/$($pickAction.id)" @{ championId = [int]$choice.id; completed = $true } | Out-Null
    }
    elseif ([int]$pickAction.championId -ne [int]$choice.id -and $S.lastHover -ne [int]$choice.id) {
        try {
            Invoke-Lcu 'PATCH' "/lol-champ-select/v1/session/actions/$($pickAction.id)" @{ championId = [int]$choice.id } | Out-Null
            Write-Log "Marcado: $($choice.name)"
        } catch { }
        $S.lastHover = [int]$choice.id
    }
}

function Set-Status($text, $color) { $lblStatus.Text = $text; $lblStatus.ForeColor = $color }

function Invoke-Step {
    if ($S.busy) { return }
    $S.busy = $true
    try {
        if (-not $S.auth) {
            $S.auth = Get-LcuAuth
            if (-not $S.auth) {
                Set-Status 'Aguardando o cliente do LoL...' ([Drawing.Color]::DarkOrange)
                if (-not $S.waiting) { Write-Log 'Aguardando o cliente do LoL abrir...'; $S.waiting = $true }
                return
            }
            $S.waiting = $false
            Write-Log 'Conectado ao cliente.'
            Fill-ChampLists
        }

        $phase = [string](Invoke-Lcu 'GET' '/lol-gameflow/v1/gameflow-phase')
        if ($phase -ne $S.lastPhase) {
            $S.lastPhase = $phase
            Set-Status "Conectado - $phase" ([Drawing.Color]::Green)
            if ($phase -ne 'ChampSelect') {
                $S.handled = @(); $S.lastHover = 0; $S.curRole = ''; $S.noPickMsg = ''; $S.lastErr = ''; $S.banTry = $null; $S.pickTry = $null
                $lblRole.Text = 'Sua rota: -'
            }
            if ($phase -ne 'ReadyCheck') { $S.rcSeen = $null }
        }

        if ($phase -eq 'ReadyCheck' -and $chkAccept.Checked) {
            if (-not $S.rcSeen) { $S.rcSeen = Get-Date }
            if (((Get-Date) - $S.rcSeen).TotalSeconds -ge [int]$numDelay.Value) {
                $rc = Invoke-Lcu 'GET' '/lol-matchmaking/v1/ready-check'
                if ($rc.playerResponse -eq 'None') {
                    Invoke-Lcu 'POST' '/lol-matchmaking/v1/ready-check/accept' | Out-Null
                    Write-Log 'Partida ACEITA!'
                    Play-Sound 'accept'
                }
            }
        }
        elseif ($phase -eq 'ChampSelect') {
            try { Invoke-ChampSelect; $S.lastErr = '' }
            catch {
                $m = $_.Exception.Message
                if ($m -ne $S.lastErr) { Write-Log "Falha na seleção: $m"; $S.lastErr = $m }
            }
        }
    }
    catch {
        if ($S.auth) { Write-Log 'Conexão perdida com o cliente.' }
        $S.auth = $null; $S.lastPhase = ''
    }
    finally { $S.busy = $false }
}

# ------------------------------------------------------------ Início
$S.cfg = Load-Cfg
$S.loading = $true
$chkAccept.Checked = [bool]$S.cfg.accept
$numDelay.Value = [Math]::Max(0, [Math]::Min(8, [int]$S.cfg.delay))
$chkBan.Checked = [bool]$S.cfg.ban
$chkPick.Checked = [bool]$S.cfg.pick
$chkLock.Checked = [bool]$S.cfg.lock
foreach ($ev in $SoundEvents.Keys) { Show-Sound $ev }
$S.loading = $false
Show-Role 'any'

foreach ($c in @($chkAccept, $chkBan, $chkPick, $chkLock)) { $c.Add_CheckedChanged({ Save-Cfg }) }
$numDelay.Add_ValueChanged({ Save-Cfg })
foreach ($cb in $cbSound.Values) { $cb.Add_SelectedIndexChanged({ param($sender, $e) Set-Sound $sender.Tag }) }
foreach ($cb in @($cbBan) + $cbPick) { $cb.Add_TextChanged({ Save-Cfg }) }
foreach ($rb in $rbRole.Values) {
    $rb.Add_CheckedChanged({ param($sender, $e) if ($sender.Checked -and -not $S.loading) { Show-Role $sender.Tag } })
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({ Invoke-Step })
$form.Add_Shown({ Write-Log 'LoL Auto iniciado.'; Invoke-Step; $timer.Start() })
$form.Add_FormClosing({ $timer.Stop(); Save-Cfg })

[void]$form.ShowDialog()
