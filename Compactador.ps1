# =====================================================================
# COMPACTADOR DE OITIVAS
# Janela para compactar e/ou dividir vídeos até o limite de anexos do SEI.
#
# Usa apenas o que já vem no Windows 11 (Windows PowerShell 5.1 e .NET),
# mais ffmpeg.exe e ffprobe.exe na mesma pasta deste arquivo.
# Não acessa a internet, não instala nada e nunca altera o vídeo original.
#
# ATENÇÃO AO EDITAR: salve sempre como "UTF-8 com BOM". Sem o BOM, o
# PowerShell 5.1 mostra os acentos errados.
# =====================================================================
param([string]$Video = '')

# ---------------------------------------------------------------------
# VALORES PADRÃO DA JANELA (altere aqui se o órgão mudar alguma regra)
# ---------------------------------------------------------------------
$PADRAO = @{
    LimiteMB     = 160   # Limite do SEI por arquivo. Conta 1 MB = 1.000.000 bytes, a leitura mais segura
    Qualidade    = 1     # 0 = Melhor imagem | 1 = Equilibrada | 2 = Menor arquivo
    Quadros      = 1     # 0 = 10 qps | 1 = 15 qps | 2 = 24 qps | 3 = manter o original
    Resolucao    = 0     # 0 = manter | 1 = até 1080 | 2 = até 720 | 3 = até 480
    Audio        = 1     # 0 = 64k | 1 = 96k | 2 = 128k
    Sobreposicao = 2     # Segundos repetidos no começo de cada parte, para não cortar falas
}

# Níveis de compressão por opção de qualidade (número maior = arquivo menor)
$NIVEIS   = @(23, 28, 32)
$QUADROS  = @(10, 15, 24, 0)
$ALTURAS  = @(0, 1080, 720, 480)
$AUDIOS   = @(64, 96, 128)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------
# VERIFICAÇÃO INICIAL
# ---------------------------------------------------------------------
# Se a política de segurança do órgão puser o PowerShell em modo restrito,
# nenhuma janela pode ser aberta. Avisa pelo Bloco de Notas.
if ("$($ExecutionContext.SessionState.LanguageMode)" -ne 'FullLanguage') {
    $aviso = "$env:TEMP\compactador_aviso.txt"
    Set-Content -LiteralPath $aviso -Encoding Unicode -Value @(
        'O Compactador de Oitivas não pôde ser aberto.', '',
        'A política de segurança deste computador restringe scripts do PowerShell',
        "(modo de linguagem: $($ExecutionContext.SessionState.LanguageMode)).", '',
        'Encaminhe esta mensagem à equipe de informática e peça a liberação do arquivo:',
        "$PSCommandPath")
    Start-Process notepad.exe -ArgumentList "`"$aviso`""
    exit 1
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$TITULO        = 'Compactador de Oitivas'
$INVARIANTE    = [Globalization.CultureInfo]::InvariantCulture
$PTBR          = [Globalization.CultureInfo]::GetCultureInfo('pt-BR')
$PASTA_LOG     = Join-Path $env:LOCALAPPDATA 'CompactadorOitivas'
$ARQUIVO_LOG   = Join-Path $PASTA_LOG 'ultima_execucao.txt'

$script:ffmpeg     = $null
$script:ffprobe    = $null
$script:info       = $null     # dados do vídeo escolhido
$script:pastaSaida = $null     # $null = mesma pasta do vídeo
$script:ocupado    = $false
$script:cancelar   = $false
$script:codificador = $null    # descoberto no primeiro uso
$script:criados    = @()

# ---------------------------------------------------------------------
# FUNÇÕES DE APOIO
# ---------------------------------------------------------------------
function Write-Registro([string]$Texto) {
    try {
        if (-not (Test-Path -LiteralPath $PASTA_LOG)) { [void][IO.Directory]::CreateDirectory($PASTA_LOG) }
        [IO.File]::AppendAllText($ARQUIVO_LOG, "$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')  $Texto`r`n", [Text.Encoding]::UTF8)
    } catch { }   # o registro nunca pode atrapalhar o trabalho
}

function Show-Mensagem([string]$Texto, [string]$Icone = 'Information', [string]$Botoes = 'OK') {
    if ($script:janela -and $script:janela.IsVisible) {
        # Em perguntas, "Não" é a resposta padrão: um Enter distraído não cancela o trabalho
        $padrao = if ($Botoes -eq 'YesNo') { 'No' } else { 'OK' }
        return [Windows.MessageBox]::Show($script:janela, $Texto, $TITULO, $Botoes, $Icone, $padrao)
    }
    return [Windows.MessageBox]::Show($Texto, $TITULO, $Botoes, $Icone)
}

function Find-Programa([string]$Nome) {
    foreach ($p in @("$PSScriptRoot\$Nome", "$PSScriptRoot\ffmpeg\$Nome", "$PSScriptRoot\bin\$Nome", "$PSScriptRoot\ffmpeg\bin\$Nome")) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $cmd = Get-Command $Nome -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Path }
    return $null
}

function Format-Tamanho([double]$Bytes) {
    if ($Bytes -ge 1e9) { return ($Bytes / 1e9).ToString('0.0', $PTBR) + ' GB' }
    if ($Bytes -ge 1e7) { return ($Bytes / 1e6).ToString('0', $PTBR) + ' MB' }
    return ($Bytes / 1e6).ToString('0.0', $PTBR) + ' MB'
}

function Format-Duracao([double]$Segundos) {
    $t = [TimeSpan]::FromSeconds([math]::Round($Segundos))
    if ($t.TotalHours -ge 1) { return '{0} h {1:00} min' -f [int][math]::Floor($t.TotalHours), $t.Minutes }
    if ($t.TotalMinutes -ge 1) { return '{0} min {1:00} s' -f $t.Minutes, $t.Seconds }
    return "$($t.Seconds) s"
}

# (Em [math]::Min/Max, use sempre 1.0 e não 1: com inteiro, o PowerShell arredonda o resultado.)
# Números para o ffmpeg sempre com ponto decimal (o Windows em português usa vírgula)
function ConvertTo-Numero([double]$n) { return $n.ToString('0.###', $INVARIANTE) }

# Monta a linha de comando com aspas onde for preciso
function Join-Argumentos([string[]]$Lista) {
    return (($Lista | ForEach-Object { if ($_ -match '[\s&()^;,]' -or $_ -eq '') { '"' + $_ + '"' } else { $_ } }) -join ' ')
}

function New-Processo([string]$Programa, [string[]]$Argumentos, [string]$PastaTrabalho = '') {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName               = $Programa
    $psi.Arguments              = Join-Argumentos $Argumentos
    $psi.UseShellExecute        = $false
    $psi.CreateNoWindow         = $true
    if ($PastaTrabalho) {
        # Andamento e erros vão para arquivos nesta pasta. É mais simples e seguro do que ler
        # a saída do programa ao vivo, o que poderia travar a janela.
        $psi.WorkingDirectory = $PastaTrabalho
        $psi.EnvironmentVariables['FFREPORT'] = 'file=erros.txt:level=16'
    } else {
        $psi.RedirectStandardOutput = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    }
    Write-Registro "$([IO.Path]::GetFileName($Programa)) $($psi.Arguments)"
    return [Diagnostics.Process]::Start($psi)
}

# Deixa a janela responder a cliques enquanto o ffmpeg trabalha
function Update-Janela {
    $script:janela.Dispatcher.Invoke([Action] { }, [Windows.Threading.DispatcherPriority]::Background)
}

# ---------------------------------------------------------------------
# FFMPEG
# ---------------------------------------------------------------------
function Get-InfoVideo([string]$Caminho) {
    $p = New-Processo $script:ffprobe @('-v', 'error', '-show_entries',
        'format=duration:stream=codec_type,width,height:stream_disposition=attached_pic', '-of', 'json', $Caminho)
    $saida = $p.StandardOutput.ReadToEndAsync()
    if (-not $p.WaitForExit(60000)) { $p.Kill(); throw 'O arquivo demorou demais para ser lido. Se ele estiver na rede, copie para o computador e tente de novo.' }
    $dados = $null
    try { $dados = $saida.Result | ConvertFrom-Json } catch { }
    $video = $null; $temAudio = $false; $duracao = 0.0
    if ($dados) {
        foreach ($s in @($dados.streams)) {
            if ($s.codec_type -eq 'video' -and -not $video -and -not ($s.disposition -and $s.disposition.attached_pic -eq 1)) { $video = $s }
            if ($s.codec_type -eq 'audio') { $temAudio = $true }
        }
        # conversão direta usa ponto decimal, independente do idioma do Windows
        if ($dados.format -and "$($dados.format.duration)" -match '^[\d.]+$') { $duracao = [double]$dados.format.duration }
    }
    if (-not $video) {
        throw 'Este arquivo não parece ser um vídeo válido, ou está danificado.'
    }
    if ($duracao -le 0) { throw 'Não foi possível descobrir a duração deste vídeo. O arquivo pode estar incompleto ou danificado.' }
    return [PSCustomObject]@{
        Caminho = $Caminho; Nome = [IO.Path]::GetFileName($Caminho); Bytes = (New-Object IO.FileInfo $Caminho).Length
        Duracao = $duracao; Largura = [int]$video.width; Altura = [int]$video.height; TemAudio = $temAudio
    }
}

# Executa o ffmpeg mostrando o progresso. Devolve $true se deu certo.
# $De e $Ate dizem qual trecho da barra (0 a 100) esta etapa ocupa.
function Invoke-FFmpeg([string[]]$Argumentos, [double]$Duracao, [string]$Texto, [double]$De, [double]$Ate) {
    $arqAndamento = Join-Path $script:pastaTemp 'andamento.txt'
    $arqErros     = Join-Path $script:pastaTemp 'erros.txt'
    [IO.File]::Delete($arqErros)
    [IO.File]::WriteAllText($arqAndamento, '')
    $p = New-Processo $script:ffmpeg (@('-hide_banner', '-nostdin', '-nostats', '-loglevel', 'error', '-progress', 'andamento.txt', '-y') + $Argumentos) $script:pastaTemp
    # Prioridade menor: o computador continua utilizável durante a compactação
    try { $p.PriorityClass = 'BelowNormal' } catch { }
    try {
        $relogio = [Diagnostics.Stopwatch]::StartNew()
        $ultimaLeitura = -1000
        while (-not $p.HasExited) {
            if ($relogio.ElapsedMilliseconds - $ultimaLeitura -ge 500) {
                $ultimaLeitura = $relogio.ElapsedMilliseconds
                $us = Read-Andamento $arqAndamento
                if ($us -gt 0) {
                    $f = [math]::Min(1.0, $us / 1e6 / [math]::Max(0.1, $Duracao))
                    Set-Progresso ($De + ($Ate - $De) * $f) $Texto $f $relogio.Elapsed.TotalSeconds
                }
            }
            Update-Janela
            if ($script:cancelar) { throw 'Cancelado' }
            Start-Sleep -Milliseconds 40
        }
        $p.WaitForExit()
        $codigo = $p.ExitCode
        if ($codigo -ne 0) {
            $script:ultimoErro = ''
            try { $script:ultimoErro = [IO.File]::ReadAllText($arqErros) } catch { }
            Write-Registro "Código ${codigo}: $($script:ultimoErro)"
            return $false
        }
        return $true
    }
    finally {
        if (-not $p.HasExited) { try { $p.Kill(); [void]$p.WaitForExit(5000) } catch { } }
        $p.Dispose()
    }
}

# Lê o fim do arquivo de andamento e devolve o tempo já processado, em microssegundos
function Read-Andamento([string]$Arquivo) {
    try {
        $fs = New-Object IO.FileStream $Arquivo, 'Open', 'Read', 'ReadWrite'
        try {
            if ($fs.Length -gt 2048) { [void]$fs.Seek(-2048, 'End') }
            $texto = (New-Object IO.StreamReader $fs).ReadToEnd()
        } finally { $fs.Dispose() }
        $achados = [regex]::Matches($texto, 'out_time_us=(\d+)')
        if ($achados.Count) { return [double]$achados[$achados.Count - 1].Groups[1].Value }
    } catch { }
    return 0
}

# Parâmetros de cada codificador, do mais rápido ao mais compatível
function Get-ArgsCodificador([string]$Nome, [int]$Nivel) {
    switch ($Nome) {
        'h264_qsv'   { return @('-c:v', 'h264_qsv', '-global_quality', "$Nivel", '-pix_fmt', 'nv12') }
        'h264_nvenc' { return @('-c:v', 'h264_nvenc', '-rc', 'vbr', '-cq', "$Nivel", '-b:v', '0', '-pix_fmt', 'yuv420p') }
        'h264_amf'   { return @('-c:v', 'h264_amf', '-rc', 'cqp', '-qp_i', "$Nivel", '-qp_p', "$($Nivel + 2)", '-pix_fmt', 'nv12') }
        default      { return @('-c:v', 'libx264', '-preset', 'veryfast', '-crf', "$Nivel", '-pix_fmt', 'yuv420p') }
    }
}

# Testa de verdade qual aceleração por placa de vídeo funciona neste computador
function Get-Codificador {
    if ($script:codificador) { return $script:codificador }
    $script:codificador = 'libx264'
    foreach ($c in @('h264_qsv', 'h264_nvenc', 'h264_amf')) {
        $teste = @('-f', 'lavfi', '-i', 'color=size=640x360:rate=15', '-frames:v', '15') + (Get-ArgsCodificador $c 28) + @('-f', 'null', '-')
        if (Invoke-FFmpeg $teste 1 'Preparando...' 0 0) { $script:codificador = $c; break }
    }
    Write-Registro "Codificador escolhido: $($script:codificador)"
    return $script:codificador
}

function Get-MensagemErro {
    $e = "$($script:ultimoErro)"
    if ($e -match 'No space left|ENOSPC') { return 'Não há espaço livre suficiente no disco. Libere espaço ou escolha outra pasta em "Mais opções".' }
    if ($e -match 'Permission denied|Access is denied') { return 'Sem permissão para gravar nesta pasta, ou o arquivo está aberto em outro programa. Escolha outra pasta em "Mais opções".' }
    if ($e -match 'Invalid data|moov atom') { return 'O vídeo parece estar danificado ou incompleto.' }
    return 'O ffmpeg não conseguiu processar este vídeo.'
}

function Compress-Video($Info, [string]$Destino, $Op, [double]$De, [double]$Ate) {
    $filtros = @()
    if ($Op.Quadros -gt 0) { $filtros += "fps=$($Op.Quadros)" }
    # Reduz a altura só quando ela for maior que a escolhida. O H.264 exige medidas pares.
    if ($Op.Altura -gt 0 -and $Info.Altura -gt $Op.Altura) { $filtros += "scale=-2:$($Op.Altura)" }
    else { $filtros += 'scale=trunc(iw/2)*2:trunc(ih/2)*2' }

    $antes  = @('-i', $Info.Caminho, '-map', '0:v:0', '-map', '0:a?', '-vf', ($filtros -join ','))
    # Um quadro completo a cada 5 s: permite dividir o vídeo com precisão depois
    $depois = @('-force_key_frames', 'expr:gte(t,n_forced*5)', '-c:a', 'aac', '-b:a', "$($Op.Audio)k", '-ac', '1',
        '-movflags', '+faststart', $Destino)

    $cod = 'libx264'
    if ($Op.Acelerar) { $cod = Get-Codificador }
    $ok = Invoke-FFmpeg ($antes + (Get-ArgsCodificador $cod $Op.Nivel) + $depois) $Info.Duracao 'Compactando' $De $Ate
    if (-not $ok -and $cod -ne 'libx264') {
        # A placa de vídeo recusou este arquivo: refaz pelo processador
        Write-Registro 'Aceleração falhou; tentando pelo processador.'
        $script:codificador = 'libx264'
        $ok = Invoke-FFmpeg ($antes + (Get-ArgsCodificador 'libx264' $Op.Nivel) + $depois) $Info.Duracao 'Compactando' $De $Ate
    }
    if (-not $ok) { throw (Get-MensagemErro) }
}

# Descobre quanto do arquivo já "passou" em vários instantes do vídeo. Trechos com mais
# movimento (tela compartilhada, por exemplo) pesam mais e precisam de partes mais curtas.
function Get-CurvaTamanho($Info) {
    $curva = @([PSCustomObject]@{ T = 0.0; B = 0.0 })
    try {
        $passo = [math]::Max(2.0, $Info.Duracao / 300)
        $pontos = for ($t = $passo; $t -lt $Info.Duracao; $t += $passo) { "$(ConvertTo-Numero $t)%+#1" }
        $p = New-Processo $script:ffprobe @('-v', 'error', '-select_streams', 'v:0', '-read_intervals', ($pontos -join ','),
            '-show_entries', 'packet=pts_time,pos', '-of', 'csv=p=0', $Info.Caminho)
        foreach ($l in ($p.StandardOutput.ReadToEnd() -split "`n")) {
            if ($l -match '^([\d.]+),(\d+)') {
                $t = [double]$Matches[1]; $b = [double]$Matches[2]
                if ($t -gt $curva[-1].T -and $b -gt $curva[-1].B) { $curva += [PSCustomObject]@{ T = $t; B = $b } }
            }
        }
        $p.WaitForExit()
    } catch { Write-Registro "Curva de tamanho indisponível: $_" }
    $curva += [PSCustomObject]@{ T = [double]$Info.Duracao; B = [math]::Max([double]$Info.Bytes, $curva[-1].B + 1) }
    return $curva
}

# Instantes de corte para que as $n partes tenham mais ou menos o mesmo tamanho em MB
function Get-PontosCorte($Curva, [int]$n) {
    $total = $Curva[-1].B
    $pontos = @(0.0); $k = 1
    for ($i = 1; $i -lt $n; $i++) {
        $alvo = $total * $i / $n
        while ($Curva[$k].B -lt $alvo) { $k++ }
        $a = $Curva[$k - 1]; $b = $Curva[$k]
        $pontos += $a.T + ($b.T - $a.T) * ($alvo - $a.B) / ($b.B - $a.B)
    }
    return $pontos + $Curva[-1].T
}

# Divide sem recodificar (rápido e sem perda). Se alguma parte passar do limite, refaz com mais partes.
function Split-Video($Info, [string]$PastaTemp, [string]$Ext, $Op, [double]$De, [double]$Ate) {
    $n = $Op.Partes
    if ($n -eq 0) { $n = [int][math]::Max(2, [math]::Ceiling($Info.Bytes / ($Op.Limite * 0.98))) }
    $curva = $null
    if ($Op.Partes -eq 0) { $curva = Get-CurvaTamanho $Info }
    while ($true) {
        # Número de partes escolhido pela pessoa: duração igual. Automático: tamanho igual.
        $pontos = if ($curva) { Get-PontosCorte $curva $n } else { 0..$n | ForEach-Object { $Info.Duracao * $_ / $n } }
        $menorTrecho = (1..$n | ForEach-Object { $pontos[$_] - $pontos[$_ - 1] } | Measure-Object -Minimum).Minimum
        if ($menorTrecho -lt $Op.Sobreposicao + 1) {
            throw 'As partes ficariam curtas demais. Aumente o limite de tamanho ou diminua o número de partes.'
        }
        $partes = @()
        for ($i = 0; $i -lt $n; $i++) {
            $inicio = [math]::Max(0.0, $pontos[$i] - $Op.Sobreposicao)
            $args1  = @('-ss', (ConvertTo-Numero $inicio), '-i', $Info.Caminho)
            # A última parte vai até o fim do arquivo, sem marcar duração
            if ($i -lt $n - 1) { $args1 += @('-t', (ConvertTo-Numero ($pontos[$i + 1] - $inicio))) }
            $arq = Join-Path $PastaTemp "parte_$($i + 1)$Ext"
            $args1 += @('-map', '0:v:0', '-map', '0:a?', '-c', 'copy', '-avoid_negative_ts', 'make_zero')
            if ($Ext -match '^\.(mp4|m4v|mov)$') { $args1 += @('-movflags', '+faststart') }
            $args1 += $arq
            $a = $De + ($Ate - $De) * $i / $n
            $b = $De + ($Ate - $De) * ($i + 1) / $n
            if (-not (Invoke-FFmpeg $args1 ($pontos[$i + 1] - $inicio) "Dividindo: parte $($i + 1) de $n" $a $b)) { throw (Get-MensagemErro) }
            $partes += $arq
        }
        $maior = ($partes | ForEach-Object { (New-Object IO.FileInfo $_).Length } | Measure-Object -Maximum).Maximum
        # Confere se cada parte tem a duração esperada (um original incompleto geraria partes faltando)
        $script:divisaoIncompleta = $false
        for ($i = 0; $i -lt $n; $i++) {
            $esperado = $pontos[$i + 1] - [math]::Max(0.0, $pontos[$i] - $Op.Sobreposicao)
            $real = 0.0
            try { $real = (Get-InfoVideo $partes[$i]).Duracao } catch { }
            if ($real -lt $esperado - 3) { $script:divisaoIncompleta = $true; Write-Registro "Parte $($i + 1): esperado $esperado s, obtido $real s" }
        }
        # Com número fixo de partes, respeita a escolha da pessoa e apenas avisa no final
        if ($maior -le $Op.Limite -or $Op.Partes -gt 0) { return $partes }
        Write-Registro "Com $n partes, a maior ficou com $maior bytes. Refazendo."
        $partes | ForEach-Object { [IO.File]::Delete($_) }
        $n = [int][math]::Max($n + 1, [math]::Ceiling($n * $maior / $Op.Limite))
    }
}

# Leva os arquivos prontos para a pasta final, sem nunca sobrescrever nada
function Move-Resultado([string[]]$Arquivos, [string]$Pasta, [string]$Base, [string]$Ext) {
    $total = $Arquivos.Count
    for ($v = 1; ; $v++) {
        $extra = if ($v -gt 1) { "_$v" } else { '' }
        $nomes = @(if ($total -eq 1) { "${Base}_compactado$extra$Ext" }
            else { 1..$total | ForEach-Object { "${Base}${extra}_parte_${_}_de_$total$Ext" } })
        $destinos = @($nomes | ForEach-Object { Join-Path $Pasta $_ })
        if (-not ($destinos | Where-Object { Test-Path -LiteralPath $_ })) { break }
    }
    for ($i = 0; $i -lt $total; $i++) { [IO.File]::Move($Arquivos[$i], $destinos[$i]) }
    return $destinos
}

# ---------------------------------------------------------------------
# JANELA
# ---------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Compactador de Oitivas" Width="720" SizeToContent="Height" MinWidth="560"
        WindowStartupLocation="CenterScreen" Background="#F3F4F6" AllowDrop="True"
        FontFamily="Segoe UI" FontSize="15" Foreground="#1F2937" UseLayoutRounding="True">
  <Window.Resources>
    <Style x:Key="Cartao" TargetType="Border">
      <Setter Property="Background" Value="White"/>
      <Setter Property="BorderBrush" Value="#D1D5DB"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="6"/>
      <Setter Property="Padding" Value="18,14"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
    </Style>
    <Style x:Key="Passo" TargetType="TextBlock">
      <Setter Property="FontSize" Value="17"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,0,0,10"/>
    </Style>
    <Style x:Key="Dica" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#4B5563"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="White"/>
      <Setter Property="Foreground" Value="#1F2937"/>
      <Setter Property="BorderBrush" Value="#9CA3AF"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="5" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="#111827"/>
                <Setter TargetName="b" Property="BorderThickness" Value="2"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Principal" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#1D4ED8"/>
      <Setter Property="BorderBrush" Value="#1D4ED8"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="Margin" Value="0,4"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="Margin" Value="0,4"/>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Margin" Value="0,3"/>
    </Style>
  </Window.Resources>

  <DockPanel>
  <!-- Rodapé fixo: o botão Iniciar fica sempre visível, mesmo em telas pequenas -->
  <StackPanel DockPanel.Dock="Bottom" Margin="18,8,18,10">
    <Button x:Name="btnIniciar" Style="{StaticResource Principal}" Content="Iniciar" FontSize="18" Padding="16,12" IsEnabled="False" Margin="0,0,0,10"/>
    <TextBlock Style="{StaticResource Dica}" HorizontalAlignment="Center" Text="O vídeo original nunca é alterado nem apagado."/>
  </StackPanel>
  <ScrollViewer VerticalScrollBarVisibility="Auto">
    <StackPanel Margin="18,16,18,0">

      <!-- TELA 1: ESCOLHAS -->
      <StackPanel x:Name="telaEscolhas">
        <Border Style="{StaticResource Cartao}">
          <StackPanel>
            <TextBlock Style="{StaticResource Passo}" Text="1. Escolha o vídeo"/>
            <DockPanel>
              <Button x:Name="btnEscolher" DockPanel.Dock="Left" Style="{StaticResource Principal}" Content="Procurar vídeo..." VerticalAlignment="Center"/>
              <StackPanel Margin="16,0,0,0" VerticalAlignment="Center">
                <TextBlock x:Name="txtNome" Text="Nenhum vídeo escolhido" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="txtDados" Style="{StaticResource Dica}" Text="Você também pode arrastar o vídeo para esta janela."/>
              </StackPanel>
            </DockPanel>
            <Border x:Name="painelAviso" Background="#ECFDF5" BorderBrush="#6EE7B7" BorderThickness="1" CornerRadius="5" Padding="12,8" Margin="0,12,0,0" Visibility="Collapsed">
              <TextBlock x:Name="txtAviso" TextWrapping="Wrap" FontSize="14"/>
            </Border>
          </StackPanel>
        </Border>

        <Border Style="{StaticResource Cartao}">
          <StackPanel>
            <TextBlock Style="{StaticResource Passo}" Text="2. O que fazer com ele?"/>
            <RadioButton x:Name="opAuto" GroupName="modo" IsChecked="True">
              <StackPanel Margin="6,0,0,0">
                <TextBlock FontWeight="SemiBold" Text="Preparar para o SEI (recomendado)"/>
                <TextBlock x:Name="txtAuto" Style="{StaticResource Dica}"/>
              </StackPanel>
            </RadioButton>
            <RadioButton x:Name="opCompactar" GroupName="modo">
              <StackPanel Margin="6,0,0,0">
                <TextBlock FontWeight="SemiBold" Text="Só compactar"/>
                <TextBlock Style="{StaticResource Dica}" Text="Gera um único arquivo menor, mesmo que passe do limite."/>
              </StackPanel>
            </RadioButton>
            <RadioButton x:Name="opDividir" GroupName="modo">
              <StackPanel Margin="6,0,0,0">
                <TextBlock FontWeight="SemiBold" Text="Só dividir em partes"/>
                <TextBlock Style="{StaticResource Dica}" Text="Mantém a qualidade original. É rápido, mas gera mais arquivos."/>
              </StackPanel>
            </RadioButton>
          </StackPanel>
        </Border>

        <Expander x:Name="expOpcoes" Header="Mais opções (não é preciso mexer)" Margin="2,0,0,12">
          <Border Style="{StaticResource Cartao}" Margin="0,8,0,0">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="190"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
              </Grid.RowDefinitions>
              <TextBlock Grid.Row="0" Text="Limite por arquivo" VerticalAlignment="Center"/>
              <StackPanel Grid.Row="0" Grid.Column="1" Orientation="Horizontal">
                <TextBox x:Name="edLimite" Width="70" MaxLength="5" AutomationProperties.Name="Limite por arquivo em MB"/><TextBlock Text="MB" Margin="8,0" VerticalAlignment="Center"/>
              </StackPanel>
              <TextBlock Grid.Row="1" Text="Qualidade da imagem" VerticalAlignment="Center"/>
              <ComboBox x:Name="cbQualidade" Grid.Row="1" Grid.Column="1" AutomationProperties.Name="Qualidade da imagem">
                <ComboBoxItem Content="Melhor imagem (arquivo maior)"/>
                <ComboBoxItem Content="Equilibrada"/>
                <ComboBoxItem Content="Menor arquivo (imagem pior)"/>
              </ComboBox>
              <TextBlock Grid.Row="2" Text="Tamanho da imagem" VerticalAlignment="Center"/>
              <ComboBox x:Name="cbResolucao" Grid.Row="2" Grid.Column="1" AutomationProperties.Name="Tamanho da imagem">
                <ComboBoxItem Content="Manter o original"/>
                <ComboBoxItem Content="Reduzir para 1080p"/>
                <ComboBoxItem Content="Reduzir para 720p"/>
                <ComboBoxItem Content="Reduzir para 480p (arquivo menor)"/>
              </ComboBox>
              <TextBlock Grid.Row="3" Text="Quadros por segundo" VerticalAlignment="Center"/>
              <ComboBox x:Name="cbQuadros" Grid.Row="3" Grid.Column="1" AutomationProperties.Name="Quadros por segundo">
                <ComboBoxItem Content="10 (arquivo menor)"/>
                <ComboBoxItem Content="15 (suficiente para depoimentos)"/>
                <ComboBoxItem Content="24 (movimento mais natural)"/>
                <ComboBoxItem Content="Manter o original"/>
              </ComboBox>
              <TextBlock Grid.Row="4" Text="Qualidade do som" VerticalAlignment="Center"/>
              <ComboBox x:Name="cbAudio" Grid.Row="4" Grid.Column="1" AutomationProperties.Name="Qualidade do som">
                <ComboBoxItem Content="Básica (64 kbps)"/>
                <ComboBoxItem Content="Boa para voz (96 kbps)"/>
                <ComboBoxItem Content="Alta (128 kbps)"/>
              </ComboBox>
              <TextBlock Grid.Row="5" Text="Número de partes" VerticalAlignment="Center"/>
              <ComboBox x:Name="cbPartes" Grid.Row="5" Grid.Column="1" AutomationProperties.Name="Número de partes"/>
              <TextBlock Grid.Row="6" Text="Repetir entre as partes" VerticalAlignment="Center"/>
              <StackPanel Grid.Row="6" Grid.Column="1" Orientation="Horizontal">
                <TextBox x:Name="edSobreposicao" Width="70" MaxLength="2" AutomationProperties.Name="Segundos repetidos entre as partes"/>
                <TextBlock Text="segundos, para não cortar falas" Margin="8,0" VerticalAlignment="Center"/>
              </StackPanel>
              <TextBlock Grid.Row="7" Text="Salvar em" VerticalAlignment="Center"/>
              <DockPanel Grid.Row="7" Grid.Column="1" Margin="0,4">
                <Button x:Name="btnPasta" DockPanel.Dock="Right" Content="Alterar..." Padding="12,4" Margin="8,0,0,0"/>
                <TextBlock x:Name="txtPasta" Text="Mesma pasta do vídeo" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
              </DockPanel>
              <CheckBox x:Name="ckAcelerar" Grid.Row="8" Grid.ColumnSpan="2" IsChecked="True" Margin="0,8,0,0" VerticalContentAlignment="Center"
                        Content="Usar a placa de vídeo para ir mais rápido, se houver"/>
            </Grid>
          </Border>
        </Expander>
      </StackPanel>

      <!-- TELA 2: ANDAMENTO -->
      <Border x:Name="telaAndamento" Style="{StaticResource Cartao}" Visibility="Collapsed">
        <StackPanel Margin="0,10">
          <TextBlock x:Name="txtEtapa" FontSize="19" FontWeight="SemiBold" Text="Preparando..."/>
          <TextBlock x:Name="txtArquivo" Style="{StaticResource Dica}" TextTrimming="CharacterEllipsis" TextWrapping="NoWrap" Margin="0,4,0,14"/>
          <ProgressBar x:Name="barra" Height="22" Minimum="0" Maximum="100" Foreground="#1D4ED8" AutomationProperties.Name="Andamento"/>
          <TextBlock x:Name="txtTempo" Margin="0,10,0,0" Text=" "/>
          <TextBlock Style="{StaticResource Dica}" Margin="0,14,0,16" Text="Você pode continuar usando o computador. Só não feche esta janela nem desligue ou suspenda o computador."/>
          <Button x:Name="btnCancelar" Content="Cancelar" HorizontalAlignment="Left"/>
        </StackPanel>
      </Border>

      <!-- TELA 3: RESULTADO -->
      <Border x:Name="telaResultado" Style="{StaticResource Cartao}" Visibility="Collapsed">
        <StackPanel Margin="0,10">
          <TextBlock x:Name="txtFim" FontSize="21" FontWeight="SemiBold" TextWrapping="Wrap"/>
          <TextBlock x:Name="txtResumo" TextWrapping="Wrap" Margin="0,8,0,12"/>
          <Border x:Name="painelLista" Background="#F9FAFB" BorderBrush="#E5E7EB" BorderThickness="1" CornerRadius="5" Padding="12,8" Margin="0,0,0,16">
            <ScrollViewer MaxHeight="260" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="lista"/></ScrollViewer>
          </Border>
          <WrapPanel>
            <Button x:Name="btnAbrir" Style="{StaticResource Principal}" Content="Abrir a pasta" Margin="0,0,10,0"/>
            <Button x:Name="btnNovo" Content="Fazer outro vídeo" Margin="0,0,10,0"/>
            <Button x:Name="btnDetalhes" Content="Ver detalhes técnicos"/>
          </WrapPanel>
        </StackPanel>
      </Border>
    </StackPanel>
  </ScrollViewer>
  </DockPanel>
</Window>
'@

function Show-Tela([string]$Nome) {
    foreach ($t in 'telaEscolhas', 'telaAndamento', 'telaResultado') {
        $ui[$t].Visibility = if ($t -eq $Nome) { 'Visible' } else { 'Collapsed' }
    }
    $ui.btnIniciar.Visibility = $ui.telaEscolhas.Visibility
}

function Set-Progresso([double]$Total, [string]$Texto, [double]$Fracao, [double]$Decorrido) {
    $ui.barra.Value   = $Total
    $ui.txtEtapa.Text = "$Texto ($([int][math]::Floor($Total))%)"
    $ui.txtTempo.Text = ' '
    # Só estima o tempo depois de alguns segundos, quando a conta fica confiável
    if ($Decorrido -gt 5 -and $Fracao -gt 0.01 -and $Fracao -lt 1) {
        $resta = $Decorrido * (1 - $Fracao) / $Fracao
        $ui.txtTempo.Text = if ($resta -lt 60) { 'Falta menos de 1 minuto' }
            elseif ($resta -lt 3600) { 'Tempo restante: cerca de {0} min' -f [int][math]::Ceiling($resta / 60) }
            else { 'Tempo restante: cerca de ' + (Format-Duracao $resta) }
    }
}

function Get-LimiteMB {
    $n = 0
    if ([int]::TryParse($ui.edLimite.Text.Trim(), [ref]$n) -and $n -ge 1) { return $n }
    return 0
}

# Atualiza textos que dependem do vídeo e do limite
function Update-Aviso {
    $mb = Get-LimiteMB
    $rotulo = if ($mb) { "$mb MB" } else { 'o limite' }
    $ui.txtAuto.Text = "Compacta o vídeo e, só se ainda passar de $rotulo, divide em partes."
    if ($script:info -and $mb -and $script:info.Bytes -le $mb * 1e6) {
        $ui.txtAviso.Text = "Este vídeo já cabe no limite de $rotulo. Você pode anexá-lo ao SEI como está."
        $ui.painelAviso.Visibility = 'Visible'
    } else { $ui.painelAviso.Visibility = 'Collapsed' }
}

function Set-Video([string]$Caminho) {
    try {
        [Windows.Input.Mouse]::OverrideCursor = [Windows.Input.Cursors]::Wait
        if (-not [IO.File]::Exists($Caminho)) { throw 'Arquivo não encontrado. Escolha um arquivo de vídeo.' }
        $i = Get-InfoVideo $Caminho
        $script:info = $i
        $ui.txtNome.Text    = $i.Nome
        $ui.txtNome.ToolTip = $i.Caminho
        $ui.txtDados.Text   = "$(Format-Tamanho $i.Bytes), $(Format-Duracao $i.Duracao)" + $(if (-not $i.TemAudio) { '. Atenção: este vídeo não tem som.' })
        $ui.btnEscolher.Content  = 'Trocar vídeo...'
        $ui.btnIniciar.IsEnabled = $true
        Update-Aviso
    }
    catch {
        Write-Registro "Falha ao abrir '$Caminho': $_"
        [Windows.Input.Mouse]::OverrideCursor = $null
        [void](Show-Mensagem $_.Exception.Message 'Warning')
    }
    finally { [Windows.Input.Mouse]::OverrideCursor = $null }
}

function Add-LinhaResultado([string]$Texto, [string]$Cor) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $Texto; $t.TextWrapping = 'Wrap'; $t.Margin = '0,3'; $t.Foreground = $Cor
    [void]$ui.lista.Children.Add($t)
}

# Lê as opções da janela. Devolve $null (com aviso) se algo estiver inválido.
function Get-Opcoes {
    $mb = Get-LimiteMB
    $s  = 0
    if (-not $mb) {
        $ui.expOpcoes.IsExpanded = $true
        [void](Show-Mensagem 'O limite por arquivo precisa ser um número inteiro, por exemplo 160.' 'Warning')
        [void]$ui.edLimite.Focus(); return $null
    }
    if (-not [int]::TryParse($ui.edSobreposicao.Text.Trim(), [ref]$s) -or $s -lt 1 -or $s -gt 60) {
        $ui.expOpcoes.IsExpanded = $true
        [void](Show-Mensagem 'Os segundos repetidos entre as partes devem ser um número de 1 a 60.' 'Warning')
        [void]$ui.edSobreposicao.Focus(); return $null
    }
    return [PSCustomObject]@{
        Modo         = $(if ($ui.opCompactar.IsChecked) { 'compactar' } elseif ($ui.opDividir.IsChecked) { 'dividir' } else { 'auto' })
        LimiteMB     = $mb
        Limite       = [double]$mb * 1e6
        Nivel        = $NIVEIS[$ui.cbQualidade.SelectedIndex]
        Altura       = $ALTURAS[$ui.cbResolucao.SelectedIndex]
        Quadros      = $QUADROS[$ui.cbQuadros.SelectedIndex]
        Audio        = $AUDIOS[$ui.cbAudio.SelectedIndex]
        Partes       = $(if ($ui.cbPartes.SelectedIndex -eq 0) { 0 } else { $ui.cbPartes.SelectedIndex + 1 })
        Sobreposicao = $s
        Acelerar     = [bool]$ui.ckAcelerar.IsChecked
    }
}

function Start-Trabalho {
    if ($script:ocupado -or -not $script:info) { return }
    $op = Get-Opcoes
    if (-not $op) { return }

    $info  = $script:info
    $pasta = if ($script:pastaSaida) { $script:pastaSaida } else { [IO.Path]::GetDirectoryName($info.Caminho) }
    $base  = [IO.Path]::GetFileNameWithoutExtension($info.Nome)
    $ext   = [IO.Path]::GetExtension($info.Nome).ToLowerInvariant()
    $temp  = Join-Path $pasta ('_compactador_temp_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))

    $script:pastaTemp = $temp
    $script:ocupado = $true; $script:cancelar = $false; $script:ultimoErro = ''; $script:criados = @()
    try { if (Test-Path -LiteralPath $ARQUIVO_LOG) { [IO.File]::Delete($ARQUIVO_LOG) } } catch { }
    Write-Registro "Início. Vídeo: $($info.Caminho) ($($info.Bytes) bytes, $($info.Duracao) s). Modo: $($op.Modo)"

    $ui.lista.Children.Clear()
    $ui.txtArquivo.Text = $info.Nome
    $ui.btnCancelar.IsEnabled = $true
    Set-Progresso 0 'Preparando' 0 0
    Show-Tela 'telaAndamento'
    $notas = @()
    try {
        try { [void][IO.Directory]::CreateDirectory($temp) }
        catch { throw 'Não foi possível gravar nesta pasta. Escolha outra em "Mais opções", no item "Salvar em".' }

        $atual = $info            # vídeo que seguirá para a divisão
        $extAtual = $ext
        $prontos = $null

        if ($op.Modo -ne 'dividir') {
            $arq = Join-Path $temp 'compactado.mp4'
            $ate = if ($op.Modo -eq 'auto') { 92 } else { 100 }
            Compress-Video $info $arq $op 0 $ate
            $novo = Get-InfoVideo $arq
            # Confere se o resultado tem a mesma duração do original
            if ([math]::Abs($novo.Duracao - $info.Duracao) -gt [math]::Max(3.0, $info.Duracao * 0.01)) {
                $notas += "Atenção: o original tem $(Format-Duracao $info.Duracao), mas o resultado ficou com $(Format-Duracao $novo.Duracao). O vídeo original pode estar danificado. Confira antes de anexar."
            }
            if ($novo.Bytes -lt $info.Bytes) { $atual = $novo; $extAtual = '.mp4'; $prontos = @($arq) }
            elseif ($op.Modo -eq 'compactar' -or ($info.Bytes -le $op.Limite -and $op.Partes -eq 0)) {
                $ui.txtFim.Text = 'Este vídeo já está bem compactado'
                $ui.txtResumo.Text = 'Compactar de novo deixaria o arquivo maior, então nenhum arquivo foi criado. ' +
                    $(if ($info.Bytes -le $op.Limite) { 'O original já cabe no limite e pode ser anexado como está.' }
                      else { 'Para anexá-lo ao SEI, use "Só dividir em partes" ou escolha "Menor arquivo" em "Mais opções".' })
                Show-Fim $false; return
            }
            else { $notas += 'O vídeo já estava bem compactado, então foi apenas dividido, sem perda de qualidade.' }
        }

        $precisaDividir = ($op.Modo -eq 'dividir') -or
            ($op.Modo -eq 'auto' -and ($atual.Bytes -gt $op.Limite -or $op.Partes -gt 0))
        if ($precisaDividir) {
            if ($op.Modo -eq 'dividir' -and $op.Partes -eq 0 -and $info.Bytes -le $op.Limite) {
                $ui.txtFim.Text = 'Não é preciso dividir'
                $ui.txtResumo.Text = "Este vídeo já cabe no limite de $($op.LimiteMB) MB, então nenhum arquivo foi criado. Se quiser dividir mesmo assim, escolha o número de partes em ""Mais opções""."
                Show-Fim $false; return
            }
            $de = if ($op.Modo -eq 'auto') { 92 } else { 0 }
            $prontos = @(Split-Video $atual $temp $extAtual $op $de 100)
            if ($script:divisaoIncompleta) {
                $notas += 'Atenção: alguma parte ficou mais curta do que deveria. O vídeo original pode estar incompleto ou danificado. Confira antes de anexar.'
            }
        }

        $script:criados = @(Move-Resultado $prontos $pasta $base $extAtual)

        # --- Resultado ---
        $soma = 0; $acima = 0
        foreach ($c in $script:criados) {
            $b = (New-Object IO.FileInfo $c).Length; $soma += $b
            if ($b -gt $op.Limite) { $acima++; Add-LinhaResultado "$([IO.Path]::GetFileName($c))  ($(Format-Tamanho $b), acima do limite)" '#B45309' }
            else { Add-LinhaResultado "$([IO.Path]::GetFileName($c))  ($(Format-Tamanho $b))" '#1F2937' }
        }
        $qtd = $script:criados.Count
        $ui.txtFim.Text = if ($acima) { 'Terminou, mas passou do limite' } elseif ($notas -match '^Atenção') { 'Terminou, mas confira o resultado' } else { 'Pronto!' }
        $r = if ($qtd -eq 1) { "O vídeo foi de $(Format-Tamanho $info.Bytes) para $(Format-Tamanho $soma)." }
             else { "O vídeo foi dividido em $qtd partes. Anexe todas ao processo, na ordem." }
        if ($acima -eq 0) { $r += $(if ($qtd -eq 1) { " Cabe no limite de $($op.LimiteMB) MB." } else { " Todas cabem no limite de $($op.LimiteMB) MB." }) }
        elseif ($qtd -eq 1) { $r += ' Para caber no SEI, use "Preparar para o SEI", que também divide o vídeo.' }
        else { $r += ' Para caber no SEI, deixe o número de partes em "Automático".' }
        $ui.txtResumo.Text = (@($r) + $notas) -join "`n`n"
        Write-Registro 'Concluído.'
        Show-Fim $true
    }
    catch {
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        if ($script:cancelar) {
            Write-Registro 'Cancelado.'
            Show-Tela 'telaEscolhas'
        } else {
            Write-Registro "ERRO: $($e.Message)`r`n$($_.ScriptStackTrace)"
            $ui.txtFim.Text = 'Não deu certo'
            $ui.txtResumo.Text = "$($e.Message)`n`nO vídeo original continua intacto."
            Show-Fim $false
        }
    }
    finally {
        $script:ocupado = $false
        try { if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp, $true) } }
        catch { Write-Registro "Não foi possível apagar a pasta temporária $temp : $_" }
    }
}

function Show-Fim([bool]$Criou) {
    $ui.painelLista.Visibility = if ($Criou) { 'Visible' } else { 'Collapsed' }
    $ui.btnAbrir.Visibility    = if ($Criou) { 'Visible' } else { 'Collapsed' }
    $ui.btnNovo.Content        = if ($Criou) { 'Fazer outro vídeo' } else { 'Voltar' }
    Show-Tela 'telaResultado'
    # Pisca na barra de tarefas/traz à frente quando a pessoa está em outro programa
    if ($script:janela.WindowState -eq 'Minimized') { $script:janela.WindowState = 'Normal' }
    [void]$script:janela.Activate()
}

# ---------------------------------------------------------------------
# INÍCIO
# ---------------------------------------------------------------------
try {
    $script:janela = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $xaml))
    $ui = @{}
    foreach ($n in $xaml.SelectNodes('//*[@*[local-name()="Name" and namespace-uri()="http://schemas.microsoft.com/winfx/2006/xaml"]]')) {
        $nome = $n.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
        if ($nome -ne 'b') { $ui[$nome] = $janela.FindName($nome) }
    }

    # Cabe em telas pequenas: se faltar altura, aparece a barra de rolagem
    $janela.MaxHeight = [Windows.SystemParameters]::WorkArea.Height

    $janela.Add_SizeChanged({
        $area = [Windows.SystemParameters]::WorkArea
        if ($janela.Top + $janela.ActualHeight -gt $area.Bottom) {
            $janela.Top = [math]::Max($area.Top, $area.Bottom - $janela.ActualHeight)
        }
    })

    [void]$ui.cbPartes.Items.Add('Automático (o mínimo para caber no limite)')
    2..30 | ForEach-Object { [void]$ui.cbPartes.Items.Add("$_ partes") }
    $ui.cbPartes.SelectedIndex    = 0
    $ui.cbQualidade.SelectedIndex = $PADRAO.Qualidade
    $ui.cbQuadros.SelectedIndex   = $PADRAO.Quadros
    $ui.cbResolucao.SelectedIndex = $PADRAO.Resolucao
    $ui.cbAudio.SelectedIndex     = $PADRAO.Audio
    $ui.edLimite.Text             = "$($PADRAO.LimiteMB)"
    $ui.edSobreposicao.Text       = "$($PADRAO.Sobreposicao)"
    Update-Aviso

    $script:ffmpeg  = Find-Programa 'ffmpeg.exe'
    $script:ffprobe = Find-Programa 'ffprobe.exe'
    if (-not $script:ffmpeg -or -not $script:ffprobe) {
        [void](Show-Mensagem ("Faltam os arquivos ffmpeg.exe e ffprobe.exe.`n`nEles precisam estar nesta pasta:`n$PSScriptRoot`n`n" +
            'Peça ajuda à equipe responsável ou execute "Atualizar ffmpeg.cmd", que está na mesma pasta.') 'Warning')
        exit 1
    }

    $ui.btnEscolher.Add_Click({
        $d = New-Object Microsoft.Win32.OpenFileDialog
        $d.Title  = 'Escolha o vídeo'
        $d.Filter = 'Vídeos|*.mp4;*.mkv;*.mov;*.avi;*.wmv;*.webm;*.m4v;*.mpg;*.mpeg;*.ts;*.mts;*.m2ts;*.3gp;*.flv;*.asf|Todos os arquivos|*.*'
        if ($d.ShowDialog($script:janela)) { Set-Video $d.FileName }
    })
    $janela.Add_DragOver({
        $ok = -not $script:ocupado -and $ui.telaEscolhas.IsVisible -and $_.Data.GetDataPresent([Windows.DataFormats]::FileDrop)
        $_.Effects = if ($ok) { 'Copy' } else { 'None' }
        $_.Handled = $true
    })
    $janela.Add_Drop({
        if ($script:ocupado -or -not $ui.telaEscolhas.IsVisible) { return }
        $arqs = @($_.Data.GetData([Windows.DataFormats]::FileDrop))
        if ($arqs.Count -gt 1) { [void](Show-Mensagem 'Escolha um vídeo por vez.' 'Information') }
        elseif ($arqs.Count -eq 1) { Set-Video $arqs[0] }
    })
    $ui.edLimite.Add_TextChanged({ Update-Aviso })
    $ui.btnPasta.Add_Click({
        $d = New-Object Windows.Forms.FolderBrowserDialog
        $d.Description = 'Escolha a pasta onde os arquivos prontos serão salvos'
        if ($script:pastaSaida) { $d.SelectedPath = $script:pastaSaida }
        if ("$($d.ShowDialog())" -eq 'OK') {
            $script:pastaSaida = $d.SelectedPath
            $ui.txtPasta.Text = $d.SelectedPath; $ui.txtPasta.ToolTip = $d.SelectedPath
        }
        $d.Dispose()
    })
    $ui.btnIniciar.Add_Click({ Start-Trabalho })
    $ui.btnCancelar.Add_Click({
        if ("$(Show-Mensagem 'Cancelar o que está em andamento?' 'Question' 'YesNo')" -eq 'Yes') {
            $script:cancelar = $true; $ui.btnCancelar.IsEnabled = $false
        }
    })
    $ui.btnAbrir.Add_Click({
        if ($script:criados.Count) { Start-Process explorer.exe -ArgumentList "/select,`"$($script:criados[0])`"" }
    })
    $ui.btnNovo.Add_Click({ Show-Tela 'telaEscolhas' })
    $ui.btnDetalhes.Add_Click({
        if (Test-Path -LiteralPath $ARQUIVO_LOG) { Start-Process notepad.exe -ArgumentList "`"$ARQUIVO_LOG`"" }
    })
    $janela.Add_Closing({
        if ($script:ocupado) {
            # Não fecha no meio do trabalho: cancela primeiro, para não deixar arquivos pela metade
            $_.Cancel = $true
            if ("$(Show-Mensagem 'O vídeo ainda está sendo processado. Cancelar e fechar?' 'Question' 'YesNo')" -eq 'Yes') {
                $script:cancelar = $true; $script:fecharDepois = $true
            }
        }
    })
    $script:fecharDepois = $false
    $relogioFechar = New-Object Windows.Threading.DispatcherTimer
    $relogioFechar.Interval = [TimeSpan]::FromMilliseconds(300)
    $relogioFechar.Add_Tick({ if ($script:fecharDepois -and -not $script:ocupado) { $relogioFechar.Stop(); $script:janela.Close() } })
    $relogioFechar.Start()

    # Vídeo arrastado sobre o ícone do programa
    if ($Video) { $janela.Add_ContentRendered({ if (-not $script:info) { Set-Video $Video } }) }

    [void]$janela.ShowDialog()
}
catch {
    Write-Registro "ERRO: $_`r`n$($_.ScriptStackTrace)"
    [void][Windows.MessageBox]::Show("Ocorreu um erro inesperado:`n`n$($_.Exception.Message)`n`nDetalhes em:`n$ARQUIVO_LOG", $TITULO, 'OK', 'Error')
    exit 1
}
