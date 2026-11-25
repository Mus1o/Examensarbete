#Requires -RunAsAdministrator
#Requires -Modules Hyper-V
<#
.SYNOPSIS
    Deletes the MolnLab VMs and their disks, so the lab can be rebuilt from scratch.

.DESCRIPTION
    Stops and removes fe01 and node01-03 and deletes LabRoot\vms and LabRoot\seed.
    The downloaded Ubuntu ISO and the SSH key are kept. With -IncludeNetwork the
    switches and the NAT are removed as well.

    Everything inside the lab (Ceph data, OpenNebula database, guest VMs) is lost.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$LabRoot = 'C:\MolnLab',
    [switch]$IncludeNetwork
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MolnLab.Config.ps1')

foreach ($vm in $Vms) {
    $existing = Get-VM -Name $vm.Name -ErrorAction SilentlyContinue
    if ($existing -and $PSCmdlet.ShouldProcess($vm.Name, 'Stop and delete VM')) {
        if ($existing.State -ne 'Off') { Stop-VM -Name $vm.Name -TurnOff -Force }
        Remove-VM -Name $vm.Name -Force
        Write-Host "Removed VM $($vm.Name)"
    }
}

foreach ($dir in @('vms', 'seed')) {
    $path = Join-Path $LabRoot $dir
    if ((Test-Path $path) -and $PSCmdlet.ShouldProcess($path, 'Delete folder')) {
        Remove-Item -Path $path -Recurse -Force
        Write-Host "Deleted $path"
    }
}

# Rebuilt VMs get new SSH host keys, so forget the old ones that Invoke-MolnDeploy.ps1 saved.
$knownHosts = Join-Path (Split-Path $Lab.SshKeyPath -Parent) 'known_hosts'
if ((Test-Path $knownHosts) -and $PSCmdlet.ShouldProcess($knownHosts, 'Delete saved SSH host keys')) {
    Remove-Item -Path $knownHosts -Force
}

if ($IncludeNetwork) {
    if ((Get-NetNat -Name $Lab.NatName -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess($Lab.NatName, 'Remove NAT')) {
        Remove-NetNat -Name $Lab.NatName -Confirm:$false
    }
    foreach ($switch in @($Lab.MgmtSwitch, $Lab.CephSwitch)) {
        if ((Get-VMSwitch -Name $switch -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess($switch, 'Remove switch')) {
            Remove-VMSwitch -Name $switch -Force
        }
    }
}
