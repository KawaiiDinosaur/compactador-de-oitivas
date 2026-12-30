# =====================================================================
# ATUALIZADOR DO FFMPEG / FFPROBE / FFPLAY (Windows x64 - GPL Estático)
# Fonte: https://github.com/FFmpeg-Builds/FFmpeg-Builds/releases
# =====================================================================

$ErrorActionPreference = "Stop"

# A barra de progresso do PowerShell 5.1 deixa downloads e extrações muito lentos.
# Por isso ela fica desligada, e o andamento do download é mostrado pela função abaixo.
$ProgressPreference = "SilentlyContinue"

# Garante TLS 1.2+ em ambientes PowerShell mais antigos
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Baixa um arquivo mostrando a porcentagem, atualizada no máximo duas vezes por segundo
function Save-Arquivo([string]$Url, [string]$Destino) {
    $req = [Net.HttpWebRequest]::Create($Url)
    $req.UserAgent = "atualizar-ffmpeg-ps"
    $resp = $req.GetResponse()
    $entrada = $null; $saida = $null
    try {
        $total    = $resp.ContentLength
        $entrada  = $resp.GetResponseStream()
        $saida    = [IO.File]::Create($Destino)
        $buffer   = New-Object byte[] 1048576
        $recebido = 0L
        $relogio  = [Diagnostics.Stopwatch]::StartNew()
        $proximo  = 0
        while (($n = $entrada.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $saida.Write($buffer, 0, $n)
            $recebido += $n
            if ($relogio.ElapsedMilliseconds -ge $proximo) {
                $proximo = $relogio.ElapsedMilliseconds + 500
                $texto = "{0:N0} MB" -f ($recebido / 1MB)
                if ($total -gt 0) { $texto = "{0}% ({1} de {2:N0} MB)" -f [math]::Floor(100 * $recebido / $total), $texto, ($total / 1MB) }
                Write-Host ("`rBaixando... " + $texto + "      ") -NoNewline -ForegroundColor Cyan
            }
        }
        Write-Host ("`rDownload concluído: {0:N0} MB em {1:N0} s.            " -f ($recebido / 1MB), $relogio.Elapsed.TotalSeconds) -ForegroundColor Cyan
        if ($total -gt 0 -and $recebido -ne $total) { throw "O download foi interrompido antes do fim. Tente de novo." }
    }
    finally {
        if ($saida) { $saida.Dispose() }
        if ($entrada) { $entrada.Dispose() }
        $resp.Dispose()
    }
}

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
                Data      = ([datetime]$asset.updated_at).ToUniversalTime().ToString("yyyyMMdd")
                # Identificação exata, ex: n9.1-7-gb19b76de55 (os pacotes "latest" não a trazem no nome)
                Compilacao = $(if ($asset.name -match '^ffmpeg-((?:n[\d.]+(?:-\d+-g[0-9a-f]+)?)|(?:N-\d+-g[0-9a-f]+))-win64-gpl') { $Matches[1] } else { "" })
                EhMaster  = ($asset.name -notmatch '^ffmpeg-n\d')
                Versao    = $(if ($asset.name -match '^ffmpeg-n(\d+\.\d+)') { [version]$Matches[1] } else { [version]"0.0" })
            }
        }
    }
}

if (-not $candidatos) {
    throw "Nenhum pacote win64-gpl estático encontrado nos releases recentes."
}

# Prioriza release estável (se configurado) ou o master mais recente
$escolhido = if ($preferirReleaseEstavel) {
    # Um mesmo release traz várias versões (8.1, 9.1...): fica com a maior e, nela, com a mais recente
    $maior = ($candidatos | Where-Object { -not $_.EhMaster } | Sort-Object Versao -Descending | Select-Object -First 1).Versao
    ($candidatos | Where-Object { -not $_.EhMaster -and $_.Versao -eq $maior } | Select-Object -First 1)
} else {
    ($candidatos | Where-Object { $_.EhMaster } | Select-Object -First 1)
}

if (-not $escolhido) {
    $escolhido = $candidatos | Select-Object -First 1
}

Write-Host "Pacote mais recente: $($escolhido.Nome) (tag: $($escolhido.Tag))" -ForegroundColor Green

# --- Já está atualizado? ---
# O ffmpeg informa algo como "ffmpeg version n9.1-7-gb19b76de55-20261130" (versão, compilação e data)
function Get-VersaoInstalada {
    foreach ($exe in "ffmpeg.exe", "ffprobe.exe") {
        if (-not (Test-Path -LiteralPath (Join-Path $pastaDestino $exe))) { return "" }
    }
    $versoes = foreach ($exe in "ffmpeg.exe", "ffprobe.exe") {
        try {
            $linha = & (Join-Path $pastaDestino $exe) -version | Select-Object -First 1
            if ($linha -match 'version (\S+)') { $Matches[1] } else { "" }
        } catch { "" }
    }
    # Se os dois programas forem de versões diferentes, é melhor baixar de novo
    if ($versoes[0] -ne $versoes[1]) { return "" }
    return $versoes[0]
}

$instalada = Get-VersaoInstalada
# Compilação mais recente da mesma linha do pacote escolhido
$disponivel = ($candidatos | Where-Object { $_.Compilacao -and $_.EhMaster -eq $escolhido.EhMaster -and $_.Versao -eq $escolhido.Versao } |
    Select-Object -First 1).Compilacao

$atualizado = $false
if ($instalada -match '^(.+)-(\d{8})$') {
    $compInstalada = $Matches[1]; $dataInstalada = $Matches[2]
    if ($disponivel) { $atualizado = ($compInstalada -eq $disponivel) }
    else {
        # Sem a identificação exata, compara a linha (9.1, 8.1...) e a data
        $linhaInstalada = if ($compInstalada -match '^n(\d+\.\d+)') { [version]$Matches[1] } else { [version]"0.0" }
        $atualizado = ($linhaInstalada -eq $escolhido.Versao -and $dataInstalada -ge $escolhido.Data)
    }
}

if ($instalada) { Write-Host "Versão instalada:   $instalada" } else { Write-Host "Versão instalada:   nenhuma, ou não reconhecida" }
if ($disponivel) { Write-Host "Versão disponível:  $disponivel" }
if ($atualizado) {
    Write-Host "`nVocê já tem a versão mais recente. Nada precisa ser baixado." -ForegroundColor Green
    exit 0
}

# Cria pasta temporária isolada para download e extração
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("ffmpeg_upd_" + [Guid]::NewGuid().ToString("N"))
$zipPath  = Join-Path $tempRoot $escolhido.Nome
$extract  = Join-Path $tempRoot "extraido"
New-Item -ItemType Directory -Path $extract -Force | Out-Null

try {
    Save-Arquivo $escolhido.Url $zipPath

    Write-Host "Extraindo (pode levar um minuto)..." -ForegroundColor Cyan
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