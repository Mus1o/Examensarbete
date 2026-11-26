# Shared lab settings, dot-sourced by the other MolnLab scripts.
# Keep these values in sync with ansible/inventory/hosts.yml.

$Lab = @{
    Domain       = 'nordljus.internal'
    AdminUser    = 'molnadmin'
    SshKeyPath   = Join-Path $env:USERPROFILE '.molnlab\molnlab_ed25519'

    MgmtSwitch   = 'MolnLab-Mgmt'     # internal switch + NAT, management and VM traffic
    CephSwitch   = 'MolnLab-Ceph'     # private switch, Ceph replication traffic only
    NatName      = 'MolnLab-NAT'
    MgmtPrefix   = '10.10.0'
    CephPrefix   = '10.10.1'
    PrefixLength = 24
    GatewayIp    = '10.10.0.1'        # the Windows host
    Dns          = @('1.1.1.1', '9.9.9.9')
}

# The system disk (OsDiskGB) must be larger than the Ceph disk (OsdDiskGB): Ubuntu installs on the largest disk.
# HostId is the last octet of the VM's IP on both networks.
# MAC addresses use the Hyper-V prefix 00-15-5D and are fixed so netplan can match them.
$Vms = @(
    @{ Name = 'fe01';   Role = 'frontend'; HostId = 10; Cpu = 2; MemoryGB = 3; OsDiskGB = 25; OsdDiskGB = 0
       MgmtMac = '00155D0A000A'; CephMac = $null }
    @{ Name = 'node01'; Role = 'node';     HostId = 11; Cpu = 2; MemoryGB = 4.5; OsDiskGB = 25; OsdDiskGB = 20
       MgmtMac = '00155D0A000B'; CephMac = '00155D0A010B' }
    @{ Name = 'node02'; Role = 'node';     HostId = 12; Cpu = 2; MemoryGB = 4.5; OsDiskGB = 25; OsdDiskGB = 20
       MgmtMac = '00155D0A000C'; CephMac = '00155D0A010C' }
    @{ Name = 'node03'; Role = 'node';     HostId = 13; Cpu = 2; MemoryGB = 4.5; OsDiskGB = 25; OsdDiskGB = 20
       MgmtMac = '00155D0A000D'; CephMac = '00155D0A010D' }
)
