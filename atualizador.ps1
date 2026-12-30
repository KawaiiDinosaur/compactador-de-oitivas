# =====================================================================
# ATUALIZADOR DO FFMPEG / FFPROBE / FFPLAY (Windows x64 - GPL Estático)
# Fonte: https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases
# =====================================================================

$ErrorActionPreference = "Stop"

# Garante TLS 1.2+ em ambientes PowerShell mais antigos
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$pastaDestino = $PWD.Path
$apiUrl       = "https://api.github.com/repos/FFmpeg-Builds/FFmpeg-Builds/releases?per_page=10"
$headers      = @{ "User-Agent" = "atualizar-ffmpeg-ps" }

# --- Escolha do canal ---
# $true  -> pega o build mais recente do branch de release (ex: ffmpeg-n9.1-latest-win64-gpl-9.1.zip)
# $false -> pega o build diário mais recente do master (ffmpeg-master-latest-win64-gpl.zip)
$preferirReleaseEstavel = $true

Write-Host "Consultando releases em FFmpeg-Builds/FFmpeg-Builds..." -ForegroundColor Cyan
$releases = Invoke-RestMethod -Uri $apiUrl -Headers $headers

# Coleta todos os assets win64-gpl (estáticos, sem 'shared') dos releases recentes
$candidatos = foreach ($rel in $releases) {
    foreach ($asset in $rel.assets) {
        if ($asset.name -match '^ffmpeg-.*-win64-gpl(-\d+(\.\d+)?)?\.zip$' -and $asset.name -notmatch 'shared') {
            [PSCustomObject]@{
                Tag       = $rel.tag_name
                Publicado = $rel.published_at
                Nome      = $asset.name
                Url       = $asset.browser_download_url
                EhMaster  = ($asset.name -like "ffmpeg-master-*")
            }
        }
    }
}

if (-not $candidatos) {
    throw "Nenhum pacote win64-gpl estático encontrado nos releases recentes."
}

# Prioriza release estável (se configurado) ou o master mais recente
$escolhido = if ($preferirReleaseEstavel) {
    ($candidatos | Where-Object { -not $_.EhMaster } | Select-Object -First 1)
} else {
    ($candidatos | Where-Object { $_.EhMaster } | Select-Object -First 1)
}

if (-not $escolhido) {
    $escolhido = $candidatos | Select-Object -First 1
}

Write-Host "Pacote selecionado: $($escolhido.Nome) (tag: $($escolhido.Tag))" -ForegroundColor Green

# Cria pasta temporária isolada para download e extração
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ffmpeg_upd_" + [Guid]::NewGuid().ToString("N"))
$zipPath  = Join-Path $tempRoot $escolhido.Nome
$extract  = Join-Path $tempRoot "extraido"
New-Item -ItemType Directory -Path $extract -Force | Out-Null

try {
    Write-Host "Baixando..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri $escolhido.Url -Headers $headers -OutFile $zipPath

    Write-Host "Extraindo..." -ForegroundColor Cyan
    Expand-Archive -Path $zipPath -DestinationPath $extract -Force

    # Localiza os 3 executáveis dentro da subpasta gerada pelo zip (ex: .../bin/ffmpeg.exe)
    $binarios = @("ffmpeg.exe", "ffprobe.exe", "ffplay.exe")
    foreach ($exe in $binarios) {
        $encontrado = Get-ChildItem -Path $extract -Filter $exe -Recurse | Select-Object -First 1
        if (-not $encontrado) {
            throw "Não foi possível localizar $exe dentro do pacote baixado."
        }

        $destinoExe = Join-Path $pastaDestino $exe
        Copy-Item -Path $encontrado.FullName -Destination $destinoExe -Force
        Write-Host "Atualizado: $destinoExe" -ForegroundColor Yellow
    }

    Write-Host "`nConcluído. Versão instalada:" -ForegroundColor Green
    & (Join-Path $pastaDestino "ffmpeg.exe") -version | Select-Object -First 1
}
finally {
    # Limpa arquivos temporários mesmo se ocorrer erro
    if (Test-Path $tempRoot) {
        Remove-Item -Path $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}