<#
.SYNOPSIS
  Ajusta las VMs de VirtualBox del cluster. Se corre en Windows con las VMs APAGADAS.
  (Sin acentos a proposito: PowerShell 5.1 lee mal los .ps1 UTF-8 sin BOM.)

.DESCRIPTION
  estado    Muestra estado, RAM, CPUs y disco de cada VM.
  recursos  Pone RAM/CPUs (master y workers) y saca la ISO de instalacion.
  discos    Agranda el disco de cada VM a -DiscoGB (despues: nodo-preparar.sh en cada nodo).
  clonar    Crea el worker 2 como copia completa del worker 1, con MACs nuevas
            (despues: nodo-preparar-clon.sh en el clon).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\vms.ps1 estado
  powershell -ExecutionPolicy Bypass -File .\vms.ps1 recursos -WorkerCPU 4
  powershell -ExecutionPolicy Bypass -File .\vms.ps1 discos -DiscoGB 40
  powershell -ExecutionPolicy Bypass -File .\vms.ps1 clonar
#>
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [ValidateSet('estado', 'recursos', 'discos', 'clonar')]
  [string]$Accion,
  [string]$Master = 'Rocky-Linux-DevOps',
  [string]$Worker1 = 'Rocky-Linux-DevOps-worker',
  [string]$Worker2 = 'Rocky-Linux-DevOps-worker2',
  [int]$MasterMB = 3072,
  [int]$MasterCPU = 2,
  [int]$WorkerMB = 5120,
  [int]$WorkerCPU = 3,
  [int]$DiscoGB = 40
)
$ErrorActionPreference = 'Stop'

function Find-VBoxManage {
  $dir = (Get-ItemProperty 'HKLM:\SOFTWARE\Oracle\VirtualBox' -ErrorAction SilentlyContinue).InstallDir
  if ($dir -and (Test-Path (Join-Path $dir 'VBoxManage.exe'))) { return (Join-Path $dir 'VBoxManage.exe') }
  $cmd = Get-Command VBoxManage.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  throw 'No encontre VBoxManage.exe. Instala VirtualBox 7.2.x.'
}
$vbm = Find-VBoxManage

function Invoke-VBox {
  param([string[]]$VBoxArgs)
  # VBoxManage escribe el progreso (0%...100%) en stderr; con 'Stop', PowerShell
  # 5.1 lo convierte en error. Se juzga sólo por el código de salida.
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try { $out = & $vbm @VBoxArgs 2>&1 | ForEach-Object { "$_" } }
  finally { $ErrorActionPreference = $prev }
  if ($LASTEXITCODE -ne 0) { throw "VBoxManage $($VBoxArgs -join ' ') fallo:`n$out" }
  return $out
}

function Test-VM([string]$Nombre) {
  $lista = & $vbm list vms
  return [bool]($lista | Select-String -SimpleMatch "`"$Nombre`"")
}

function Get-VMInfo([string]$Nombre) {
  $info = @{}
  foreach ($linea in (Invoke-VBox @('showvminfo', $Nombre, '--machinereadable'))) {
    if ("$linea" -match '^"?([^"=]+)"?="?(.*?)"?$') { $info[$Matches[1]] = $Matches[2] -replace '\\\\', '\' }
  }
  return $info
}

function Get-Disco([hashtable]$Info) {
  foreach ($k in $Info.Keys) {
    if ($k -match '^[^-]+-\d+-\d+$' -and $Info[$k] -match '\.(vdi|vmdk|vhd)$') {
      $ctl, $port, $dev = $k -split '-'
      return @{ Ruta = $Info[$k]; Controlador = $ctl; Puerto = $port; Dispositivo = $dev }
    }
  }
  return $null
}

function Get-CapacidadMB([string]$Ruta) {
  $m = Invoke-VBox @('showmediuminfo', 'disk', $Ruta) | Select-String 'Capacity:\s+(\d+) MBytes'
  return [int]$m.Matches[0].Groups[1].Value
}

function Assert-Apagada([string]$Nombre) {
  $estado = (Get-VMInfo $Nombre)['VMState']
  if ($estado -notin @('poweroff', 'aborted')) {
    throw "$Nombre esta '$estado'. Apagala primero (poweroff dentro de la VM, primero los workers y al final el master)."
  }
}

$todas = @($Master, $Worker1, $Worker2) | Where-Object { Test-VM $_ }
if (-not (Test-VM $Master) -or -not (Test-VM $Worker1)) {
  throw "No encuentro '$Master' o '$Worker1' en VirtualBox. Usa -Master / -Worker1 con los nombres reales."
}

switch ($Accion) {
  'estado' {
    foreach ($vm in $todas) {
      $i = Get-VMInfo $vm
      $d = Get-Disco $i
      $cap = if ($d) { '{0} GB' -f [math]::Round((Get-CapacidadMB $d.Ruta) / 1024) } else { '?' }
      [pscustomobject]@{ VM = $vm; Estado = $i['VMState']; RAM_MB = $i['memory']; CPUs = $i['cpus']; Disco = $cap; Ruta = $d.Ruta }
    }
  }

  'recursos' {
    foreach ($vm in $todas) {
      Assert-Apagada $vm
      $mb, $cpu = if ($vm -eq $Master) { $MasterMB, $MasterCPU } else { $WorkerMB, $WorkerCPU }
      Invoke-VBox @('modifyvm', $vm, '--memory', "$mb", '--cpus', "$cpu") | Out-Null
      $i = Get-VMInfo $vm
      foreach ($k in @($i.Keys)) {
        if ($k -match '^([^-]+)-(\d+)-(\d+)$' -and $i[$k] -match '\.iso$') {
          Invoke-VBox @('storageattach', $vm, '--storagectl', $Matches[1], '--port', $Matches[2], '--device', $Matches[3], '--medium', 'emptydrive') | Out-Null
          Write-Host "  $vm : ISO retirada ($($i[$k]))"
        }
      }
      Write-Host "OK $vm : $mb MB, $cpu CPUs"
    }
    $total = ($todas | ForEach-Object { if ($_ -eq $Master) { $MasterMB } else { $WorkerMB } } | Measure-Object -Sum).Sum
    $ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1MB)
    Write-Host ("Total VMs: {0} MB de {1} MB de esta PC (deja al menos 2.5 GB para Windows)" -f $total, $ram)
  }

  'discos' {
    foreach ($vm in $todas) {
      Assert-Apagada $vm
      $d = Get-Disco (Get-VMInfo $vm)
      if (-not $d) { Write-Warning "$vm sin disco .vdi"; continue }
      $actual = Get-CapacidadMB $d.Ruta
      $meta = $DiscoGB * 1024
      if ($actual -ge $meta) { Write-Host "OK $vm : ya mide $([math]::Round($actual / 1024)) GB"; continue }
      if ($d.Ruta -notmatch '\.vdi$') {
        # Un .ova importado trae discos VMDK, y VirtualBox no agranda VMDK
        # (dice 100% pero no cambia). Se convierte a VDI y se reconecta.
        $vdi = [IO.Path]::ChangeExtension($d.Ruta, '.vdi')
        if (Test-Path $vdi) {
          throw "$vm : ya existe $vdi (de un intento interrumpido). Borralo con: VBoxManage closemedium disk `"$vdi`" --delete  y repite."
        }
        Write-Host "  $vm : convirtiendo $([IO.Path]::GetFileName($d.Ruta)) a VDI (tarda unos minutos)..."
        Invoke-VBox @('clonemedium', 'disk', $d.Ruta, $vdi, '--format', 'VDI') | Out-Null
        Invoke-VBox @('storageattach', $vm, '--storagectl', $d.Controlador, '--port', $d.Puerto, '--device', $d.Dispositivo, '--type', 'hdd', '--medium', $vdi) | Out-Null
        Invoke-VBox @('closemedium', 'disk', $d.Ruta, '--delete') | Out-Null
        $d.Ruta = $vdi
      }
      Invoke-VBox @('modifymedium', 'disk', $d.Ruta, '--resize', "$meta") | Out-Null
      if ((Get-CapacidadMB $d.Ruta) -lt $meta) { throw "$vm : VirtualBox no agrando $($d.Ruta)" }
      Write-Host "OK $vm : $([math]::Round($actual / 1024)) GB -> $DiscoGB GB (corre nodo-preparar.sh dentro de la VM)"
    }
  }

  'clonar' {
    if (Test-VM $Worker2) { throw "Ya existe '$Worker2'." }
    Assert-Apagada $Worker1
    $carpeta = Split-Path (Split-Path (Get-VMInfo $Worker1)['CfgFile'])
    Write-Host "Clonando $Worker1 -> $Worker2 en $carpeta (tarda unos minutos)..."
    # Sin --options keepallmacs: VirtualBox genera MACs nuevas para todos los adaptadores.
    Invoke-VBox @('clonevm', $Worker1, '--name', $Worker2, '--register', '--mode', 'machine', '--basefolder', $carpeta) | Out-Null
    Invoke-VBox @('modifyvm', $Worker2, '--memory', "$WorkerMB", '--cpus', "$WorkerCPU") | Out-Null
    Write-Host "OK $Worker2 creado ($WorkerMB MB, $WorkerCPU CPUs)."
    Write-Host 'Siguiente: prende SOLO el clon (el worker 1 apagado), entra por SSH a la IP del worker 1'
    Write-Host 'y corre ./nodo-preparar-clon.sh'
  }
}
