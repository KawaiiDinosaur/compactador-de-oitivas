# Compactador de Oitivas

Programa com janela, para Windows 11, que compacta e divide gravações de vídeo até caberem no limite de anexos do SEI (160 MB por arquivo, ajustável). Feito para ser usado por quem tem pouca familiaridade com computadores.

Projeto independente, sem vínculo com o SEI nem com o FFmpeg.

## O que ele faz

- **Preparar para o SEI:** compacta o vídeo e, só se ainda passar do limite, divide em partes.
- **Só compactar:** gera um único arquivo menor.
- **Só dividir:** corta sem recodificar, mantendo a qualidade original.

O vídeo original nunca é alterado e nenhum arquivo existente é sobrescrito. As partes repetem alguns segundos entre si, para não cortar falas. Se o resultado ficar mais curto do que deveria, o programa avisa.

## Requisitos

- Windows 11, com o Windows PowerShell 5.1 e o .NET que já vêm nele.
- `ffmpeg.exe` e `ffprobe.exe`, que não estão incluídos neste repositório.

Nada precisa ser instalado. O programa não acessa a internet; só o atualizador do ffmpeg acessa.

## Instalação

1. Baixe o projeto em **Code > Download ZIP**.
2. Nas Propriedades do ZIP, marque **Desbloquear**, se aparecer, e extraia a pasta inteira.
3. Copie `ffmpeg.exe` e `ffprobe.exe` para a pasta, ou execute `Atualizar ffmpeg.cmd`.
4. Abra `Compactador de Oitivas.cmd`.

As instruções para quem vai usar o programa estão em `LEIA-ME.txt`.

## Configuração

Os valores padrão (limite, qualidade, quadros por segundo, som e sobreposição) ficam no começo de `Compactador.ps1`.

Ao editar os arquivos `.ps1`, salve como **UTF-8 com BOM**. Sem isso, o PowerShell 5.1 mostra os acentos errados.

## Como funciona

A interface é WPF, criada pelo próprio PowerShell. O vídeo é convertido para H.264 e AAC mono, usando a placa de vídeo (Intel, NVIDIA ou AMD) quando ela funciona, ou o processador. Na divisão automática, os cortes são calculados pelo tamanho real do arquivo ao longo do tempo, para gerar o menor número prático de partes.

## Limitações

- O limite conta 1 MB como 1.000.000 bytes, a leitura mais segura.
- Se a política de segurança do computador bloquear scripts do PowerShell, o programa não abre.
- Processa um vídeo por vez.

## Licença

[GPL-3.0](LICENSE). Você pode usar, alterar e distribuir; versões alteradas que forem distribuídas precisam manter o código aberto sob a mesma licença.
