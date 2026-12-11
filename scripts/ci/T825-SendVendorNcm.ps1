param([string]$Kit = $PSScriptRoot)
$ErrorActionPreference = 'Stop'
$ids = ConvertFrom-StringData (Get-Content -Raw (Join-Path $Kit 'vendor-identities.txt'))
$file = Join-Path $Kit 'vendor.img'
if ($ids.new -notmatch '^[0-9a-f]{64}$' -or $ids.bytes -notmatch '^[0-9]+$') { throw 'Invalid manifest' }
if ((Get-Item $file).Length -ne [long]$ids.bytes) { throw 'Incorrect image size' }
if ((Get-FileHash $file -Algorithm SHA256).Hash.ToLowerInvariant() -cne $ids.new) { throw 'Incorrect local SHA256' }
$local = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Parse('172.16.42.2'),0)
$client = [System.Net.Sockets.TcpClient]::new($local)
$inputFile = $null
try {
    $task = $client.ConnectAsync('172.16.42.1',8765)
    if (-not $task.Wait(15000)) { throw 'Connect timed out; check NCM interface' }
    $task.GetAwaiter().GetResult()
    $client.SendTimeout = 60000
    $client.ReceiveTimeout = 60000
    $stream = $client.GetStream()
    $header = [System.Text.Encoding]::ASCII.GetBytes("T825V20"+[char]10+$ids.new+[char]10)
    $stream.Write($header,0,$header.Length)
    $inputFile = [System.IO.File]::OpenRead($file)
    $inputFile.CopyTo($stream,1048576)
    $stream.Flush()
    $client.Client.Shutdown([System.Net.Sockets.SocketShutdown]::Send)
    $reply = New-Object byte[] 9
    $offset = 0
    while ($offset -lt $reply.Length) {
        $n = $stream.Read($reply,$offset,$reply.Length-$offset)
        if ($n -le 0) { throw 'Receiver closed without confirmation' }
        $offset += $n
    }
    if ([System.Text.Encoding]::ASCII.GetString($reply) -cne ("RECEIVED"+[char]10)) { throw 'Invalid receiver response' }
    Write-Host 'TRANSPORT COMPLETE. Wait for VENDOR20 update VERIFIED on tablet. Not an installation verdict.'
} finally {
    if ($null -ne $inputFile) { $inputFile.Dispose() }
    $client.Dispose()
}
