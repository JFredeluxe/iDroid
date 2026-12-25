# SPDX-License-Identifier: GPL-3.0-or-later

# Boots iOS under ikernel in an emulated arm64 computer on a Windows PC, once for each set of jobs
# (guest.sh). Everything it downloads and writes stays in this folder, but QEMU, which winget installs.
$ErrorActionPreference = 'Stop'
$d = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $d
$status = Join-Path $d 'pc-status.txt'
function Say($t) { $l = "$(Get-Date -Format HH:mm) $t"; Write-Host $l; Add-Content -Path $status -Value $l -Encoding ascii }
function Fetch($url, $file, $bytes) {
  if ((Test-Path $file) -and ($bytes -eq 0 -or (Get-Item $file).Length -eq $bytes)) { return }
  $part = "$file.part"
  for ($i = 1; $i -le 8; $i++) {
    & curl.exe -L --fail --retry 5 -C - -o $part $url
    if ($LASTEXITCODE -eq 0 -and ($bytes -eq 0 -or (Get-Item $part).Length -eq $bytes)) { Move-Item -Force $part $file; return }
    Start-Sleep 5
  }
  throw "could not download $url"
}
try {
  Say 'started'
  $ram = [math]::Floor((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
  $free = [math]::Floor((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB)
  $cores = (Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum
  $disk = [math]::Floor((Get-Item $d).PSDrive.Free / 1GB)
  Say "PC: $ram GB of memory, $free GB free, $cores cores, $disk GB of disk free"
  if ($disk -lt 70) { throw 'needs 70 GB of free disk' }
  $mem = [math]::Min(12, $free - 2)
  if ($mem -lt 7) { throw "needs 9 GB of free memory: close WSM and other big apps, then run this again" }

  $q = @("$env:ProgramFiles\qemu", "${env:ProgramFiles(x86)}\qemu") | Where-Object { Test-Path "$_\qemu-system-aarch64.exe" } | Select-Object -First 1
  if (-not $q) {
    Say 'installing QEMU (Windows may ask you to allow it)'
    & winget install -e --id SoftwareFreedomConservancy.QEMU --source winget --accept-package-agreements --accept-source-agreements
    $q = "$env:ProgramFiles\qemu"
    if (-not (Test-Path "$q\qemu-system-aarch64.exe")) { throw 'QEMU did not install' }
  }
  Say "QEMU: $((& "$q\qemu-system-aarch64.exe" --version)[0])"

  Say 'downloading Ubuntu for ARM'
  $base = 'https://cloud-images.ubuntu.com/noble/current'
  $img = 'noble-server-cloudimg-arm64.img'
  if (-not (Test-Path $img)) {
    Fetch "$base/$img" $img 0
    $want = ((& curl.exe -sL --fail "$base/SHA256SUMS") | Where-Object { $_ -match [regex]::Escape($img) + '$' }).Split(' ')[0]
    if ((Get-FileHash $img -Algorithm SHA256).Hash -ne $want) { Remove-Item $img; throw 'the Ubuntu download is damaged: run this again' }
  }
  Say 'downloading iOS from Apple (10 GB)'
  $size = [int64](Get-Content ipsw-size.txt)
  Fetch (Get-Content ipsw-url.txt) 'ios.ipsw' $size
  if (-not (Test-Path ios.checked)) {
    Say 'checking the iOS file'
    if ((Get-FileHash ios.ipsw -Algorithm SHA256).Hash -ne (Get-Content ipsw-sha256.txt)) { Remove-Item ios.ipsw; throw 'the iOS download is damaged: run this again' }
    Set-Content ios.checked 'ok'
  }

  if (-not (Test-Path disk.qcow2)) {
    & "$q\qemu-img.exe" create -q -f qcow2 -F qcow2 -b $img disk.qcow2 100G
    if ($LASTEXITCODE -ne 0) { throw 'could not make the disk' }
  }
  $fw = Get-ChildItem $q -Recurse -Filter edk2-aarch64-code.fd | Select-Object -First 1
  if (-not $fw) { throw 'QEMU has no ARM firmware' }
  $a = @('-M', 'virt,gic-version=3', '-cpu', 'neoverse-n1', '-accel', 'tcg,thread=multi,tb-size=1024',
    '-smp', [math]::Max(4, [math]::Min(8, $cores)), '-m', "${mem}G", '-bios', "`"$($fw.FullName)`"",
    '-drive', 'file=disk.qcow2,if=virtio,cache=unsafe,discard=unmap', '-drive', 'file=ios.ipsw,if=virtio,format=raw,readonly=on',
    '-drive', 'file=seed.iso,if=virtio,format=raw,readonly=on', '-nic', 'user,model=virtio-net-pci',
    '-device', 'virtio-serial-pci', '-chardev', 'file,id=l,path=logs.txt,append=on', '-device', 'virtserialport,chardev=l,name=logs',
    '-display', 'none', '-monitor', 'none', '-serial', 'file:results.txt')
  # A run that failed left its lines here: only this one's count.
  if (Test-Path results.txt) { Move-Item -Force results.txt results-before.txt }
  Say 'running. This takes hours: leave this window open and the PC awake.'
  $p = Start-Process -FilePath "$q\qemu-system-aarch64.exe" -ArgumentList $a -WorkingDirectory $d -PassThru -NoNewWindow -RedirectStandardError 'qemu-errors.txt'
  $null = $p.Handle
  $p.PriorityClass = 'BelowNormal'
  # Keeps the PC from sleeping while this runs (the screen may turn off).
  Add-Type -Name P -Namespace W -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
  $seen = 0
  while (-not $p.HasExited) {
    [void][W.P]::SetThreadExecutionState([uint32]'0x80000001')
    Start-Sleep 15
    try {
      $lines = @(Select-String -Path results.txt -Pattern '@@ .*' | ForEach-Object { $_.Matches[0].Value })
      while ($seen -lt $lines.Count) { Write-Host $lines[$seen]; $seen++ }
    } catch { }  # only what this window shows: the file may not be there yet, or be busy
  }
  Say "the emulator ended ($($p.ExitCode))"
} catch { Say "STOPPED: $_" }
Read-Host 'Finished. Press Enter to close'
