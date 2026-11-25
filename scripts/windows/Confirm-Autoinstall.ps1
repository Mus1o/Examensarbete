#Requires -RunAsAdministrator
#Requires -Modules Hyper-V
<#
.SYNOPSIS
    Answers "yes" to the Ubuntu "Continue with autoinstall?" prompt in every running lab VM.

.DESCRIPTION
    The Ubuntu installer asks for confirmation before it wipes the disk. Run this once the
    prompt is visible in the VM consoles (about 1-2 minutes after New-MolnLab.ps1 starts
    the VMs). It types "yes" + Enter through the Hyper-V virtual keyboard.

.PARAMETER Name
    VM names to answer for. Defaults to every lab VM that is running.
#>
[CmdletBinding()]
param([string[]]$Name)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'MolnLab.Config.ps1')

if (-not $Name) { $Name = $Vms | ForEach-Object { $_.Name } }

foreach ($vmName in $Name) {
    $vm = Get-VM -Name $vmName -ErrorAction SilentlyContinue
    if (-not $vm -or $vm.State -ne 'Running') {
        Write-Host "$vmName is not running - skipped"
        continue
    }
    $system = Get-CimInstance -Namespace 'root\virtualization\v2' -ClassName 'Msvm_ComputerSystem' `
        -Filter "ElementName='$vmName'"
    $keyboard = Get-CimAssociatedInstance -InputObject $system -ResultClassName 'Msvm_Keyboard'
    Invoke-CimMethod -InputObject $keyboard -MethodName 'TypeText' -Arguments @{ asciiText = 'yes' } | Out-Null
    Invoke-CimMethod -InputObject $keyboard -MethodName 'TypeKey' -Arguments @{ keyCode = 13 } | Out-Null
    Write-Host "Sent 'yes' to $vmName"
}
