# Windows: the flaky network of docs/DOWNLOADS_TEST_PLAN.md W-11: the cable's adapter off for 8 s in every 30 s, for 10 minutes.
# Needs administrator rights, only for Disable-NetAdapter and Enable-NetAdapter.
# First run 2026-12-13: 20 cuts. -Name is the adapter that's up (Get-NetAdapter).
# It changes nothing else, and always turns the adapter back on at the end.
param([string]$Name = 'Ethernet 2', [int]$Minutes = 10)
$log = Join-Path $env:TEMP 'cinemakom-flaky.log'
function Note($t) { Add-Content $log ("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $t) }
Set-Content $log "started $(Get-Date), adapter '$Name'"
# A safety net of its own: if this window is closed early, another process still turns the adapter on.
$net = "Start-Sleep $($Minutes * 60 + 60); Enable-NetAdapter -Name '$Name' -Confirm:`$false"
Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', $net
$end = (Get-Date).AddMinutes($Minutes)
try {
  while ((Get-Date) -lt $end) {
    Start-Sleep 22
    Disable-NetAdapter -Name $Name -Confirm:$false -ErrorAction Stop; Note 'off'
    Start-Sleep 8
    Enable-NetAdapter -Name $Name -Confirm:$false -ErrorAction Stop; Note 'on'
  }
} catch { Note "stopped: $_" } finally {
  Enable-NetAdapter -Name $Name -Confirm:$false; Note 'FINISHED, the adapter is on'
}
