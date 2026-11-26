#Requires -RunAsAdministrator
#Requires -Modules Hyper-V
<#
.SYNOPSIS
    Builds the MolnLab Hyper-V lab: networks, VMs and an unattended Ubuntu 24.04 install.

.DESCRIPTION
    Creates, on this Windows host:
      * MolnLab-Mgmt  - internal switch with NAT (10.10.0.0/24, gateway 10.10.0.1 on the host)
      * MolnLab-Ceph  - private switch for Ceph replication traffic (10.10.1.0/24)
      * fe01          - OpenNebula front-end (Sunstone portal)
      * node01-03     - KVM hypervisors that also run Ceph (one extra disk each for the OSD)

    Each VM boots the Ubuntu Server live ISO plus a small CIDATA seed ISO that holds an
    autoinstall config (static IP, hostname, SSH key, admin user). The installer asks
    "Continue with autoinstall?" once per VM; the script answers "yes" through the Hyper-V
    virtual keyboard (Confirm-Autoinstall.ps1 does the same by hand).

    An install is done when the VM powers off, or reboots into the new system and accepts
    the lab SSH key. The script then ejects the ISOs, boots from the system disk and waits
    until SSH answers.

    The script is safe to re-run: existing switches, keys, ISOs and VMs are kept.

.PARAMETER IsoPath
    Path to an Ubuntu Server 24.04 live ISO. If omitted, the latest 24.04.x ISO is
    downloaded from releases.ubuntu.com and its SHA-256 checksum is verified.

.PARAMETER LabRoot
    Folder for VM disks, ISOs and seed images. Default C:\MolnLab.

.EXAMPLE
    .\New-MolnLab.ps1
.EXAMPLE
    .\New-MolnLab.ps1 -IsoPath D:\iso\ubuntu-24.04.3-live-server-amd64.iso
#>
[CmdletBinding()]
param(
    [string]$IsoPath,
    [string]$LabRoot = 'C:\MolnLab',
    [int]$InstallTimeoutMinutes = 60
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

. (Join-Path $PSScriptRoot 'MolnLab.Config.ps1')

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

function Write-Step([string]$Message) {
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Get-UbuntuIso {
    param([string]$Path, [string]$Folder)

    if ($Path) {
        if (-not (Test-Path $Path)) { throw "ISO not found: $Path" }
        return (Resolve-Path $Path).Path
    }

    $existing = Get-ChildItem -Path $Folder -Filter 'ubuntu-24.04*-live-server-amd64.iso' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if ($existing) { return $existing.FullName }

    $base = 'https://releases.ubuntu.com/noble'
    # The server sends no Content-Type, so PowerShell returns the body as bytes, not text.
    $sums = (Invoke-WebRequest -Uri "$base/SHA256SUMS" -UseBasicParsing).Content
    if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
    # SHA256SUMS can list several point releases (24.04.3, 24.04.4, ...). Take the newest.
    $match = [regex]::Matches($sums, '(?m)^([0-9a-f]{64}) \*?(ubuntu-24\.04(\.\d+)?-live-server-amd64\.iso)$') |
        Sort-Object { [int]('0' + $_.Groups[3].Value.TrimStart('.')) } -Descending | Select-Object -First 1
    if (-not $match) { throw 'Could not find the live server ISO in SHA256SUMS.' }
    $hash = $match.Groups[1].Value
    $name = $match.Groups[2].Value
    $target = Join-Path $Folder $name

    Write-Host "Downloading $name (about 3 GB)..."
    Invoke-WebRequest -Uri "$base/$name" -OutFile $target -UseBasicParsing

    $actual = (Get-FileHash -Path $target -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $hash) {
        Remove-Item $target -Force
        throw "Checksum mismatch for $name. The download was deleted."
    }
    return $target
}

function New-LabSshKey {
    param([string]$KeyPath)
    if (Test-Path $KeyPath) { return }
    $dir = Split-Path $KeyPath -Parent
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    # Start-Process passes the raw command line, so -N "" reaches ssh-keygen as an empty passphrase.
    $keygenArgs = "-t ed25519 -q -f `"$KeyPath`" -N `"`" -C molnlab"
    $p = Start-Process -FilePath 'ssh-keygen.exe' -ArgumentList $keygenArgs -Wait -NoNewWindow -PassThru
    if ($p.ExitCode -ne 0) { throw 'ssh-keygen failed. Is the Windows OpenSSH client installed?' }
}

function New-CidataIso {
    # Writes an ISO9660+Joliet image labelled CIDATA (cloud-init NoCloud seed) using the
    # built-in Windows IMAPI2 COM API, so no extra tools are needed.
    param([string]$SourceDir, [string]$Path)

    if (-not ('MolnLab.IsoWriter' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
namespace MolnLab {
    public static class IsoWriter {
        public static void Write(string path, object stream, int blockSize, int totalBlocks) {
            IStream source = (IStream)stream;
            byte[] buffer = new byte[blockSize];
            IntPtr bytesRead = Marshal.AllocHGlobal(sizeof(int));
            try {
                using (FileStream target = File.Create(path)) {
                    for (int i = 0; i < totalBlocks; i++) {
                        source.Read(buffer, blockSize, bytesRead);
                        target.Write(buffer, 0, Marshal.ReadInt32(bytesRead));
                    }
                }
            } finally {
                Marshal.FreeHGlobal(bytesRead);
            }
        }
    }
}
'@
    }

    $fsi = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $fsi.FileSystemsToCreate = 3   # ISO9660 + Joliet (Joliet keeps the lower-case file names)
    $fsi.VolumeName = 'CIDATA'
    $fsi.Root.AddTree($SourceDir, $false)
    $image = $fsi.CreateResultImage()
    [MolnLab.IsoWriter]::Write($Path, $image.ImageStream, $image.BlockSize, $image.TotalBlocks)
}

function ConvertTo-NetplanMac([string]$HyperVMac) {
    ($HyperVMac -split '(..)' | Where-Object { $_ }) -join ':' | ForEach-Object { $_.ToLowerInvariant() }
}

function New-AutoinstallUserData {
    param([hashtable]$Vm, [string]$PublicKey)

    $mgmtMac = ConvertTo-NetplanMac $Vm.MgmtMac
    $dns = ($Lab.Dns | ForEach-Object { $_ }) -join ', '
    $mgmtIp = "$($Lab.MgmtPrefix).$($Vm.HostId)/$($Lab.PrefixLength)"

    if ($Vm.Role -eq 'node') {
        # The management NIC is enslaved to br0 so OpenNebula VMs can share the network.
        $cephMac = ConvertTo-NetplanMac $Vm.CephMac
        $cephIp = "$($Lab.CephPrefix).$($Vm.HostId)/$($Lab.PrefixLength)"
        $network = @"
    version: 2
    ethernets:
      eth0:
        match:
          macaddress: "$mgmtMac"
        set-name: eth0
        dhcp4: false
      eth1:
        match:
          macaddress: "$cephMac"
        set-name: eth1
        dhcp4: false
        addresses: [$cephIp]
    bridges:
      br0:
        interfaces: [eth0]
        dhcp4: false
        addresses: [$mgmtIp]
        routes:
          - to: default
            via: $($Lab.GatewayIp)
        nameservers:
          addresses: [$dns]
        parameters:
          stp: false
          forward-delay: 0
"@
    }
    else {
        $network = @"
    version: 2
    ethernets:
      eth0:
        match:
          macaddress: "$mgmtMac"
        set-name: eth0
        dhcp4: false
        addresses: [$mgmtIp]
        routes:
          - to: default
            via: $($Lab.GatewayIp)
        nameservers:
          addresses: [$dns]
"@
    }

    return @"
#cloud-config
autoinstall:
  version: 1
  locale: en_US.UTF-8
  keyboard:
    layout: se
  timezone: Europe/Stockholm
  refresh-installer:
    update: false
  source:
    id: ubuntu-server-minimal
  storage:
    layout:
      name: direct
      match:
        size: largest
  network:
$network
  ssh:
    install-server: true
    allow-pw: false
  packages:
    - linux-cloud-tools-virtual
  user-data:
    hostname: $($Vm.Name)
    fqdn: $($Vm.Name).$($Lab.Domain)
    manage_etc_hosts: false
    users:
      - name: $($Lab.AdminUser)
        gecos: MolnLab administrator
        groups: [sudo]
        shell: /bin/bash
        sudo: "ALL=(ALL) NOPASSWD:ALL"
        lock_passwd: true
        ssh_authorized_keys:
          - $PublicKey
  shutdown: poweroff
"@
}

function Initialize-LabNetwork {
    if (-not (Get-VMSwitch -Name $Lab.MgmtSwitch -ErrorAction SilentlyContinue)) {
        New-VMSwitch -Name $Lab.MgmtSwitch -SwitchType Internal | Out-Null
        Write-Host "Created internal switch $($Lab.MgmtSwitch)"
    }

    $ifAlias = "vEthernet ($($Lab.MgmtSwitch))"
    $hasIp = Get-NetIPAddress -InterfaceAlias $ifAlias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object IPAddress -eq $Lab.GatewayIp
    if (-not $hasIp) {
        New-NetIPAddress -InterfaceAlias $ifAlias -IPAddress $Lab.GatewayIp -PrefixLength $Lab.PrefixLength | Out-Null
        Write-Host "Gave the host $($Lab.GatewayIp) on $ifAlias"
    }

    if (-not (Get-NetNat -Name $Lab.NatName -ErrorAction SilentlyContinue)) {
        $prefix = "$($Lab.MgmtPrefix).0/$($Lab.PrefixLength)"
        try {
            New-NetNat -Name $Lab.NatName -InternalIPInterfaceAddressPrefix $prefix | Out-Null
        }
        catch {
            throw "Could not create NAT $prefix. Windows allows few NAT networks; remove unused ones with Get-NetNat / Remove-NetNat (Docker Desktop and WSL can own one). Error: $_"
        }
        Write-Host "Created NAT $($Lab.NatName) for $prefix"
    }

    if (-not (Get-VMSwitch -Name $Lab.CephSwitch -ErrorAction SilentlyContinue)) {
        New-VMSwitch -Name $Lab.CephSwitch -SwitchType Private | Out-Null
        Write-Host "Created private switch $($Lab.CephSwitch)"
    }
}

function New-LabVm {
    param([hashtable]$Vm, [string]$InstallerIso, [string]$SeedIso)

    if (Get-VM -Name $Vm.Name -ErrorAction SilentlyContinue) {
        Write-Host "$($Vm.Name) already exists - skipped"
        return $false
    }

    $vmDir = Join-Path $LabRoot "vms\$($Vm.Name)"
    New-Item -ItemType Directory -Force -Path $vmDir | Out-Null

    $osDisk = Join-Path $vmDir "$($Vm.Name)-os.vhdx"
    New-VM -Name $Vm.Name -Generation 2 -Path (Join-Path $LabRoot 'vms') `
        -MemoryStartupBytes ($Vm.MemoryGB * 1GB) `
        -NewVHDPath $osDisk -NewVHDSizeBytes ($Vm.OsDiskGB * 1GB) `
        -SwitchName $Lab.MgmtSwitch | Out-Null

    # Nested virtualization needs static memory and the CPU extensions exposed.
    Set-VM -Name $Vm.Name -ProcessorCount $Vm.Cpu -StaticMemory -AutomaticCheckpointsEnabled $false `
        -AutomaticStopAction ShutDown -AutomaticStartAction Nothing
    Set-VMProcessor -VMName $Vm.Name -ExposeVirtualizationExtensions $true
    Set-VMFirmware -VMName $Vm.Name -SecureBootTemplate MicrosoftUEFICertificateAuthority

    $mgmtNic = Get-VMNetworkAdapter -VMName $Vm.Name | Select-Object -First 1
    Rename-VMNetworkAdapter -VMNetworkAdapter $mgmtNic -NewName 'mgmt'
    Set-VMNetworkAdapter -VMName $Vm.Name -Name 'mgmt' -StaticMacAddress $Vm.MgmtMac

    if ($Vm.Role -eq 'node') {
        # Guest VMs on br0 send frames with their own MAC addresses.
        Set-VMNetworkAdapter -VMName $Vm.Name -Name 'mgmt' -MacAddressSpoofing On
        Add-VMNetworkAdapter -VMName $Vm.Name -Name 'ceph' -SwitchName $Lab.CephSwitch -StaticMacAddress $Vm.CephMac

        $osdDisk = Join-Path $vmDir "$($Vm.Name)-osd.vhdx"
        New-VHD -Path $osdDisk -SizeBytes ($Vm.OsdDiskGB * 1GB) -Dynamic | Out-Null
        Add-VMHardDiskDrive -VMName $Vm.Name -Path $osdDisk
    }

    Add-VMDvdDrive -VMName $Vm.Name -Path $InstallerIso
    Add-VMDvdDrive -VMName $Vm.Name -Path $SeedIso
    $installerDrive = Get-VMDvdDrive -VMName $Vm.Name | Where-Object Path -eq $InstallerIso
    Set-VMFirmware -VMName $Vm.Name -FirstBootDevice $installerDrive

    Write-Host "Created $($Vm.Name): $($Vm.Cpu) vCPU, $($Vm.MemoryGB) GB RAM, IP $($Lab.MgmtPrefix).$($Vm.HostId)"
    return $true
}

function Get-OsDiskBytes {
    param([hashtable]$Vm)
    $path = Join-Path $LabRoot "vms\$($Vm.Name)\$($Vm.Name)-os.vhdx"
    if (Test-Path $path) { return (Get-Item $path).Length }
    return 0
}

function Test-LabLogin {
    # True when the installed system accepts the lab key. The installer's live session
    # also runs an SSH server, but it does not know this key, so it cannot fool the check.
    param([hashtable]$Vm)
    $ip = "$($Lab.MgmtPrefix).$($Vm.HostId)"
    $knownHosts = Join-Path $env:TEMP 'molnlab-probe-known_hosts'
    $savedPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # in PowerShell 5.1, ssh's stderr must not stop the script
    try {
        & ssh.exe -i $Lab.SshKeyPath -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no `
            -o "UserKnownHostsFile=$knownHosts" "$($Lab.AdminUser)@$ip" true 2>&1 | Out-Null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        $ErrorActionPreference = $savedPreference
        Remove-Item $knownHosts -Force -ErrorAction SilentlyContinue
    }
}

function Test-LabInstalled {
    # The installer either powers the VM off or reboots it into the new system.
    param([hashtable]$Vm)
    if ((Get-VM -Name $Vm.Name).State -eq 'Off') { return ((Get-OsDiskBytes -Vm $Vm) -gt 1GB) }
    return (Test-LabLogin -Vm $Vm)
}

function Complete-LabVm {
    # Ejects the installer and seed ISOs and boots from the system disk. Safe to run again.
    # The empty DVD drives stay: the installer ejects its own media, and Hyper-V then
    # refuses to remove such a drive ("cannot be found").
    param([hashtable]$Vm)
    $dvdsWithMedia = @(Get-VMDvdDrive -VMName $Vm.Name | Where-Object { $_.Path })
    $firstBoot = (Get-VMFirmware -VMName $Vm.Name).BootOrder | Select-Object -First 1
    $bootsFromDisk = $firstBoot -and $firstBoot.Device -and $firstBoot.Device.GetType().Name -like '*HardDiskDrive*'
    if ($dvdsWithMedia.Count -gt 0 -or -not $bootsFromDisk) {
        if ((Get-VM -Name $Vm.Name).State -ne 'Off') { Stop-VM -Name $Vm.Name -Force }
        if ((Get-VM -Name $Vm.Name).State -ne 'Off') { Stop-VM -Name $Vm.Name -TurnOff -Force }
        foreach ($dvd in $dvdsWithMedia) {
            Set-VMDvdDrive -VMName $Vm.Name -ControllerNumber $dvd.ControllerNumber -ControllerLocation $dvd.ControllerLocation -Path $null
        }
        $osDrive = Get-VMHardDiskDrive -VMName $Vm.Name | Sort-Object ControllerLocation | Select-Object -First 1
        Set-VMFirmware -VMName $Vm.Name -FirstBootDevice $osDrive
    }
    if ((Get-VM -Name $Vm.Name).State -eq 'Off') { Start-VM -Name $Vm.Name }
}

function Test-LabSsh {
    param([string]$Ip)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($Ip, 22, $null, $null)
        return ($async.AsyncWaitHandle.WaitOne(2000) -and $client.Connected)
    }
    catch { return $false }
    finally { $client.Close() }
}

function Wait-LabSsh {
    param([string]$Ip, [int]$TimeoutSeconds = 600)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-LabSsh -Ip $Ip) { return $true }
        Start-Sleep -Seconds 5
    }
    return $false
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$isoDir = Join-Path $LabRoot 'iso'
$seedRoot = Join-Path $LabRoot 'seed'
New-Item -ItemType Directory -Force -Path $isoDir, $seedRoot | Out-Null

Write-Step 'Checking the host'
# Ubuntu is installed on the largest disk, so the Ceph (OSD) disk must be the smaller one.
$badDisks = @($Vms | Where-Object { $_.OsdDiskGB -ge $_.OsDiskGB })
if ($badDisks.Count -gt 0) {
    throw "OsdDiskGB must be smaller than OsDiskGB in MolnLab.Config.ps1 (check: $(($badDisks | ForEach-Object { $_.Name }) -join ', '))."
}
$hostMemGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
# $Vms holds hashtables; Measure-Object -Property cannot read hashtable keys in PowerShell 5.1.
$labMemGB = ($Vms | ForEach-Object { $_.MemoryGB } | Measure-Object -Sum).Sum
Write-Host "Host RAM: $hostMemGB GB. Lab VMs need: $labMemGB GB."
if ($hostMemGB -lt ($labMemGB + 2)) {
    Write-Warning 'The host has very little RAM left over for Windows. Close other programs, or lower MemoryGB in MolnLab.Config.ps1.'
}

Write-Step 'Preparing the SSH key'
New-LabSshKey -KeyPath $Lab.SshKeyPath
$publicKey = (Get-Content "$($Lab.SshKeyPath).pub" -Raw).Trim()
Write-Host "Key: $($Lab.SshKeyPath)"

Write-Step 'Getting the Ubuntu Server 24.04 ISO'
$installerIso = Get-UbuntuIso -Path $IsoPath -Folder $isoDir
Write-Host "ISO: $installerIso"

Write-Step 'Creating Hyper-V networks'
Initialize-LabNetwork

Write-Step 'Creating seed ISOs and VMs'
foreach ($vm in $Vms) {
    $seedDir = Join-Path $seedRoot $vm.Name
    New-Item -ItemType Directory -Force -Path $seedDir | Out-Null
    $userData = New-AutoinstallUserData -Vm $vm -PublicKey $publicKey
    # cloud-init wants plain UTF-8 without BOM and LF line endings.
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $seedDir 'user-data'), ($userData -replace "`r`n", "`n"), $utf8)
    [IO.File]::WriteAllText((Join-Path $seedDir 'meta-data'), "instance-id: $($vm.Name)-install`n", $utf8)

    $seedIso = Join-Path $seedRoot "$($vm.Name)-cidata.iso"
    if (-not (Get-VM -Name $vm.Name -ErrorAction SilentlyContinue)) {
        if (Test-Path $seedIso) { Remove-Item $seedIso -Force }
        New-CidataIso -SourceDir $seedDir -Path $seedIso
    }
    New-LabVm -Vm $vm -InstallerIso $installerIso -SeedIso $seedIso | Out-Null
}

# A VM still needs its install while the installer ISO is in its DVD drive and it is not installed yet.
$toInstall = @($Vms | Where-Object {
        @(Get-VMDvdDrive -VMName $_.Name | Where-Object { $_.Path -eq $installerIso }).Count -gt 0 -and
        -not (Test-LabInstalled -Vm $_)
    })
if ($toInstall.Count -gt 0) {
    Write-Step "Installing Ubuntu on: $(($toInstall | ForEach-Object { $_.Name }) -join ', ')"
    $toInstall | Where-Object { (Get-VM -Name $_.Name).State -eq 'Off' } | ForEach-Object { Start-VM -Name $_.Name }
    Write-Host 'The installer asks "Continue with autoinstall? (yes|no)". This script answers "yes" by itself.'

    $deadline = (Get-Date).AddMinutes($InstallTimeoutMinutes)
    do {
        Start-Sleep -Seconds 20
        $running = @($toInstall | Where-Object { -not (Test-LabInstalled -Vm $_) })
        foreach ($vm in $running) {
            $state = Get-VM -Name $vm.Name
            # Booted, but nothing written to the system disk yet: the installer waits for "yes".
            if ($state.State -eq 'Running' -and $state.Uptime.TotalSeconds -gt 90 -and (Get-OsDiskBytes -Vm $vm) -lt 20MB) {
                & (Join-Path $PSScriptRoot 'Confirm-Autoinstall.ps1') -Name $vm.Name
            }
        }
        Write-Host ("[{0:HH:mm:ss}] Installing: {1}" -f (Get-Date), (($running | ForEach-Object { $_.Name }) -join ', '))
    } while ($running.Count -gt 0 -and (Get-Date) -lt $deadline)

    if ($running.Count -gt 0) {
        throw "Install did not finish in $InstallTimeoutMinutes minutes for: $(($running | ForEach-Object { $_.Name }) -join ', '). Check the VM consoles."
    }
}

Write-Step 'Booting the installed systems from disk'
$Vms | ForEach-Object { Complete-LabVm -Vm $_ }

Write-Step 'Waiting for SSH'
$failed = @()
foreach ($vm in $Vms) {
    $ip = "$($Lab.MgmtPrefix).$($vm.HostId)"
    if (Wait-LabSsh -Ip $ip) { Write-Host "$($vm.Name) ($ip) is up" }
    else { $failed += $vm.Name; Write-Warning "$($vm.Name) ($ip) does not answer on SSH" }
}
if ($failed.Count -gt 0) { throw "Not reachable: $($failed -join ', ')" }

Write-Step 'Lab VMs are ready'
Write-Host 'Next step: deploy Ceph, OpenNebula and the service catalogue:'
Write-Host "    $PSScriptRoot\Invoke-MolnDeploy.ps1" -ForegroundColor Green
