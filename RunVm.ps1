param(
    [Parameter(Mandatory=$true)][string]$ScriptPath,
    [string]$ExtraDisk = "",
    [string]$LogName = "vm.log",
    [int]$Smp = 8,
    [int]$MemMB = 4096,
    [int]$Port = 4461,
    [switch]$EnableNet
)
$ErrorActionPreference = "Stop"
$qDir  = "C:\Users\miche\msd3663-debian\qemu"
$vmDir = "C:\Users\miche\s8-debian\vm"

$scriptText = [System.IO.File]::ReadAllText($ScriptPath) -replace "`r`n","`n"
$b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($scriptText))

$cmds = New-Object System.Collections.Generic.List[string]
$cmds.Add("rm -f /tmp/run.b64 /tmp/run.sh")
for ($i = 0; $i -lt $b64.Length; $i += 800) {
    $chunk = $b64.Substring($i, [Math]::Min(800, $b64.Length - $i))
    $cmds.Add("printf '%s' '$chunk' >> /tmp/run.b64")
}
$cmds.Add("base64 -d /tmp/run.b64 > /tmp/run.sh && chmod 755 /tmp/run.sh && bash /tmp/run.sh; echo `"=== SCRIPT_RC=`$? ===`"")
$cmds.Add("sync && poweroff")

$argsList = @(
    "-L", "$qDir\share",
    "-accel", "tcg,thread=multi",
    "-m", "$MemMB",
    "-smp", "$Smp",
    "-drive", "file=$vmDir\root.qcow2,if=virtio,format=qcow2",
    "-drive", "file=$vmDir\out.img,if=virtio,format=raw",
    "-drive", "file=$vmDir\build.qcow2,if=virtio,format=qcow2"
)
if ($ExtraDisk -ne "" -and (Test-Path $ExtraDisk)) {
    $argsList += @("-drive", "file=$ExtraDisk,if=virtio,format=raw,readonly=on")
}
if ($EnableNet) {
    $argsList += @("-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0")
}
$argsList += @(
    "-serial", "tcp:127.0.0.1:$Port,server,nowait",
    "-display", "none",
    "-monitor", "none",
    "-no-reboot"
)

Write-Host "[VM] Starting QEMU (smp=$Smp mem=${MemMB}MB net=$EnableNet script=$ScriptPath)..."
$proc = Start-Process -FilePath "$qDir\qemu-system-x86_64.exe" -ArgumentList $argsList -PassThru -WindowStyle Hidden

$tcp = $null
for ($i = 0; $i -lt 100; $i++) {
    try { $tcp = New-Object System.Net.Sockets.TcpClient("127.0.0.1", $Port); break } catch { Start-Sleep -Milliseconds 200 }
}
if (-not $tcp) {
    if (-not $proc.HasExited) { $proc.Kill() }
    throw "Failed to connect to QEMU serial port $Port"
}

$stream = $tcp.GetStream()
$writer = New-Object System.IO.StreamWriter($stream)
$writer.NewLine = "`n"; $writer.AutoFlush = $true
$logPath = Join-Path $vmDir $LogName
$logSw = New-Object System.IO.StreamWriter($logPath, $false)
$logSw.AutoFlush = $true

$loggedIn = $false; $next = 0; $buf = ""; $lineBuf = ""
$rawBuf = New-Object byte[] 4096
while (-not $proc.HasExited) {
    if ($stream.DataAvailable) {
        $n = $stream.Read($rawBuf, 0, $rawBuf.Length)
        if ($n -gt 0) {
            $chunk = [System.Text.Encoding]::ASCII.GetString($rawBuf, 0, $n)
            $logSw.Write($chunk)
            $buf += $chunk
            $lineBuf += $chunk
            if ($lineBuf.Contains("`n")) {
                $lines = $lineBuf -split "`n"
                for ($k = 0; $k -lt $lines.Length - 1; $k++) {
                    $ln = $lines[$k].TrimEnd("`r")
                    if ($ln -match "===|STEP|ERROR|Error|error:|FATAL|fatal|failed|Setting up |Unpacking |LD |CC |DTC |OBJCOPY|Image|uniLoader|boot\.img|SCRIPT_RC|df -h|Filesystem|/dev/vd") {
                        Write-Host $ln
                    }
                }
                $lineBuf = $lines[$lines.Length - 1]
            }
            if ($buf.Length -gt 8192) { $buf = $buf.Substring($buf.Length - 4096) }
            if (-not $loggedIn -and $buf -match "localhost login:\s*$") {
                $loggedIn = $true; $buf = ""
                $writer.WriteLine("root")
            }
            elseif ($loggedIn -and $next -lt $cmds.Count -and $buf -match "root@localhost:[^\r\n]*#\s*$") {
                $buf = ""
                $writer.WriteLine($cmds[$next])
                $next++
            }
        }
    } else {
        Start-Sleep -Milliseconds 50
    }
}
$logSw.Close(); $tcp.Close()
Write-Host "[VM] Exited code=$($proc.ExitCode), commands=$next/$($cmds.Count), log=$logPath"
