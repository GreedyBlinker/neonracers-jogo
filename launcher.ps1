# NEON RACERS - launcher com atualizacao automatica
# Ao abrir: le o versao.json do repositorio das versoes no GitHub; se houver versao nova,
# descarrega o zip do jogo (em partes), confirma-o (SHA-256), troca a pasta "jogo"
# e abre o jogo. Sem internet (ou se algo falhar) abre a versao que já tens.
# Compativel com o Windows PowerShell 5.1 (o que vem com o Windows 10/11).

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
Add-Type -AssemblyName System.Net.Http
Add-Type -AssemblyName System.IO.Compression.FileSystem

$Here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root    = Split-Path -Parent $Here
$GameDir = Join-Path $Root 'jogo'
$Exe     = Join-Path $GameDir 'NeonRacers.exe'
$VerFile = Join-Path $GameDir 'versao.txt'

function Say([string]$t, [string]$c = 'Gray') { Write-Host $t -ForegroundColor $c }

# --- configuracao (launcher\config.txt: linhas "chave=valor") ---
$cfg = @{ repo = 'GreedyBlinker/neonracers-jogo'; token = ''; ramo = 'main' }
$cfgFile = Join-Path $Here 'config.txt'
if (Test-Path $cfgFile) {
    foreach ($line in (Get-Content $cfgFile -Encoding UTF8)) {
        $l = $line.Trim()
        if ($l -eq '' -or $l.StartsWith('#') -or -not $l.Contains('=')) { continue }
        $i = $l.IndexOf('=')
        $cfg[$l.Substring(0, $i).Trim().ToLower()] = $l.Substring($i + 1).Trim()
    }
}
$Base = "https://raw.githubusercontent.com/$($cfg.repo)/$($cfg.ramo)"
if ($env:NR_BASE) { $Base = $env:NR_BASE }   # so para testes

function New-Client {
    $h = New-Object System.Net.Http.HttpClientHandler
    $h.AllowAutoRedirect = $true
    $c = New-Object System.Net.Http.HttpClient($h)
    $c.Timeout = [TimeSpan]::FromMinutes(60)
    $c.DefaultRequestHeaders.Add('User-Agent', 'NeonRacers-Launcher')
    if ($cfg.token) {
        $c.DefaultRequestHeaders.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('token', $cfg.token)
    }
    return $c
}

function Get-Text($client, [string]$url) {
    $resp = $client.GetAsync("$url`?t=$([DateTime]::UtcNow.Ticks)").GetAwaiter().GetResult()
    if ([int]$resp.StatusCode -eq 404) { throw 'não encontrei as versões no GitHub: o repositório neonracers-jogo tem de estar público' }
    if (-not $resp.IsSuccessStatusCode) { throw "o GitHub respondeu $([int]$resp.StatusCode)" }
    return $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
}

function Save-Parts($client, $parts, [string]$dest, [string]$label) {
    $total = [long]0
    foreach ($p in $parts) { $total += [long]$p.tamanho }
    $out = [System.IO.File]::Create($dest)
    try {
        $buf = New-Object byte[] 262144
        $done = [long]0; $last = -1
        foreach ($p in $parts) {
            $resp = $client.GetAsync("$Base/$($p.nome)", [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            if (-not $resp.IsSuccessStatusCode) { throw "o download respondeu $([int]$resp.StatusCode)" }
            $in = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            try {
                while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    $out.Write($buf, 0, $n); $done += $n
                    $pct = 0
                    if ($total -gt 0) { $pct = [int](100 * $done / $total) }
                    if ($pct -ne $last) {
                        $last = $pct
                        $bar = ('#' * [int]($pct / 4)).PadRight(25, '.')
                        Write-Host -NoNewline ("`r  $label [$bar] $pct %  ({0:N1} / {1:N1} MB)   " -f ($done / 1MB), ($total / 1MB))
                    }
                }
            } finally { $in.Close() }
        }
        Write-Host ''
    } finally { $out.Close() }
}

function Get-Sha256([string]$path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $f = [System.IO.File]::OpenRead($path)
    try { return ([BitConverter]::ToString($sha.ComputeHash($f)) -replace '-', '').ToLower() }
    finally { $f.Close(); $sha.Dispose() }
}

function Start-Game {
    if (Test-Path $Exe) {
        Say 'A abrir o jogo...' 'Green'
        try { Start-Process -FilePath $Exe -WorkingDirectory $GameDir; return $true }
        catch { Say "Não consegui abrir o jogo: $($_.Exception.Message)" 'Red'; return $false }
    }
    Say 'O jogo ainda não está instalado nesta pasta e não consegui descarregá-lo.' 'Red'
    Say 'Confirma que tens internet e volta a abrir o launcher.' 'Red'
    return $false
}

Write-Host ''
Say '  N E O N   R A C E R S' 'Magenta'
Write-Host ''

$installed = ''
if (Test-Path $VerFile) { $installed = (Get-Content $VerFile -Encoding UTF8 | Select-Object -First 1).Trim() }
if (-not (Test-Path $Exe)) { $installed = '' }
if ($installed) { Say "Versão instalada: $installed" } else { Say 'Primeira vez: vou instalar o jogo.' }

$updated = $false
$notes = ''
$tmp = $null
try {
    Say 'A procurar versão nova...'
    $client = New-Client
    $info = (Get-Text $client "$Base/versao.json") | ConvertFrom-Json
    $tag = [string]$info.versao
    if ($tag -and $tag -ne $installed) {
        if (-not $info.partes) { throw "a versão $tag não tem o ficheiro do jogo" }
        Say "Versão nova: $tag" 'Cyan'

        if (Get-Process -Name 'NeonRacers' -ErrorAction SilentlyContinue) {
            Say 'O jogo está aberto. Fecha-o e carrega numa tecla para continuar...' 'Yellow'
            [void][Console]::ReadKey($true)
        }

        $tmp = Join-Path $Root '.atualizacao'
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        New-Item -ItemType Directory -Path $tmp | Out-Null
        $zipPath = Join-Path $tmp 'jogo.zip'
        Save-Parts $client @($info.partes) $zipPath 'A descarregar'
        if ($info.sha256 -and (Get-Sha256 $zipPath) -ne ([string]$info.sha256).ToLower()) {
            throw 'o download veio estragado, tenta outra vez'
        }

        Say 'A instalar...'
        $newDir = Join-Path $tmp 'jogo'
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $newDir)
        # Se o zip trouxer uma pasta la dentro, usa essa pasta
        if (-not (Test-Path (Join-Path $newDir 'NeonRacers.exe'))) {
            $inner = Get-ChildItem $newDir -Recurse -Filter 'NeonRacers.exe' | Select-Object -First 1
            if (-not $inner) { throw 'o zip não tem o NeonRacers.exe' }
            $newDir = $inner.DirectoryName
        }
        $notes = [string]$info.novidades
        Set-Content -Path (Join-Path $newDir 'versao.txt') -Value $tag -Encoding UTF8
        if ($notes) { Set-Content -Path (Join-Path $newDir 'NOVIDADES.txt') -Value ("$tag`r`n`r`n" + $notes) -Encoding UTF8 }

        # As musicas do jogador (pasta jogo\musica) passam para a versao nova
        $myMusic = Join-Path $GameDir 'musica'
        if (Test-Path $myMusic) {
            $newMusic = Join-Path $newDir 'musica'
            if (-not (Test-Path $newMusic)) { New-Item -ItemType Directory -Path $newMusic | Out-Null }
            Get-ChildItem $myMusic -Force | Where-Object { -not (Test-Path (Join-Path $newMusic $_.Name)) } |
                ForEach-Object { Copy-Item $_.FullName $newMusic -Recurse -Force }
        }

        $old = Join-Path $tmp 'antigo'
        if (Test-Path $GameDir) { Move-Item $GameDir $old }
        try { Move-Item $newDir $GameDir }
        catch { if (Test-Path $old) { Move-Item $old $GameDir }; throw }

        # O proprio launcher tambem se atualiza (vale a partir da proxima vez)
        try {
            $newPs = Get-Text $client "$Base/launcher.ps1"
            if ($newPs.Length -gt 1000 -and $newPs.Contains('NEON RACERS')) {
                $enc = New-Object System.Text.UTF8Encoding($true)
                [System.IO.File]::WriteAllText((Join-Path $Here 'launcher.ps1'), $newPs.TrimStart([char]0xFEFF), $enc)
            }
        } catch { Say "  (não consegui atualizar o launcher: $($_.Exception.Message))" 'DarkYellow' }
        $updated = $true
        Say "Atualizado para $tag!" 'Green'
    } else {
        Say 'Já tens a versão mais recente.' 'Green'
    }
} catch {
    $e = $_.Exception
    while ($e.InnerException) { $e = $e.InnerException }
    Write-Host ''
    Say "Não consegui atualizar ($($e.Message))." 'Yellow'
    if (Test-Path $Exe) { Say 'Vou abrir a versão que já tens.' 'Yellow' }
} finally {
    if ($tmp -and (Test-Path $tmp)) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

if ($notes) {
    Write-Host ''
    Say 'Novidades:' 'Cyan'
    Say $notes
}
$ok = Start-Game
if (-not $ok) { Write-Host ''; exit 1 }
if ($updated -and $notes) { Start-Sleep -Seconds 8 } else { Start-Sleep -Seconds 1 }
