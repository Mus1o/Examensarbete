# MolnLab: an automated private cloud

Degree project (Examensarbete, ITINF25, Nackademin), Case 2: "Automatisera ett litet moln".
Molnbyggarna AB builds a private cloud for the fictional customer **Nordljus Forskningsinstitut**.

| Requirement from the case | How it is met |
|---|---|
| Redundant storage | **Ceph** on three nodes, every block stored 3 times (`size 3`, `min_size 2`). One node can fail without data loss or downtime. |
| Self-service portal | **OpenNebula Sunstone**. Researchers log in, pick a ready-made template and start their own VMs within their group's quota. |
| Automatic configuration | **PowerShell** builds the Hyper-V lab and installs Ubuntu unattended, **Ansible** installs Ceph and OpenNebula, **Terraform** creates groups, users, network, image and templates, **cloud-init** configures each new VM at first boot. |

## Network map

```mermaid
flowchart LR
    internet((Internet))
    subgraph host["Windows host (Hyper-V)"]
        nat["MolnLab-NAT<br/>gateway 10.10.0.1"]
        subgraph mgmt["MolnLab-Mgmt 10.10.0.0/24 (management, Ceph public, VM network)"]
            fe01["fe01 10.10.0.10<br/>Ubuntu 24.04<br/>OpenNebula front-end, Sunstone :2616<br/>Ansible + Terraform control node"]
            n1["node01 10.10.0.11<br/>KVM, Ceph mon/mgr/OSD"]
            n2["node02 10.10.0.12<br/>KVM, Ceph mon/mgr/OSD"]
            n3["node03 10.10.0.13<br/>KVM, Ceph mon/OSD"]
            vms["Research VMs<br/>10.10.0.100-199 (br0)"]
        end
        subgraph ceph["MolnLab-Ceph 10.10.1.0/24 (private, OSD replication)"]
            c1["node01 10.10.1.11"]
            c2["node02 10.10.1.12"]
            c3["node03 10.10.1.13"]
        end
    end
    internet --- nat --- mgmt
    n1 -.- c1
    n2 -.- c2
    n3 -.- c3
```

| VM | Role | vCPU | RAM | Disks |
|---|---|---|---|---|
| fe01 | OpenNebula front-end, Sunstone, OneGate, OneFlow, control node | 2 | 4 GB | 40 GB |
| node01-03 | KVM hypervisor, Ceph monitor and OSD (node01-02 also Ceph manager) | 4 | 8 GB | 40 GB system + 60 GB OSD |

## Repository layout

| Path | What it does |
|---|---|
| `scripts/windows/MolnLab.Config.ps1` | Lab settings: names, IPs, MACs, sizes |
| `scripts/windows/New-MolnLab.ps1` | Creates switches, NAT, VMs and the unattended Ubuntu install |
| `scripts/windows/Confirm-Autoinstall.ps1` | Answers the installer's "Continue with autoinstall?" in every VM |
| `scripts/windows/Invoke-MolnDeploy.ps1` | Copies the code to fe01 and runs `deploy.sh` there |
| `scripts/windows/Remove-MolnLab.ps1` | Deletes the lab so it can be rebuilt from scratch |
| `scripts/deploy.sh` | On fe01: generates passwords, runs Ansible, then Terraform |
| `ansible/` | Roles `common`, `ceph`, `one_frontend`, `one_node`, `ceph_client`, `one_cloud`, `tooling` |
| `terraform/` | Research groups and quotas, researcher accounts, network, image, VM templates |
| `terraform/cloud-init/` | First-boot configuration of the catalogue VMs |

## Requirements

- Windows 10/11 Pro or Windows Server with Hyper-V, and nested virtualization support (Intel VT-x or AMD-V)
- 32 GB RAM or more (the lab VMs use 28 GB), about 300 GB free disk, internet access
- Windows OpenSSH client (`ssh`, `scp`, `ssh-keygen`), included in Windows 10/11

## Build the lab

Run in an **administrator** PowerShell from the repository root.

1. Create the VMs and install Ubuntu (downloads the ISO the first time):
   ```powershell
   .\scripts\windows\New-MolnLab.ps1
   ```
2. After 1-2 minutes each installer asks "Continue with autoinstall?". In a second admin PowerShell:
   ```powershell
   .\scripts\windows\Confirm-Autoinstall.ps1
   ```
   `New-MolnLab.ps1` then waits for the installs, boots the systems and checks SSH.
3. Deploy Ceph, OpenNebula and the service catalogue (takes 20-40 minutes):
   ```powershell
   .\scripts\windows\Invoke-MolnDeploy.ps1
   ```

Every step can be re-run. `Invoke-MolnDeploy.ps1 -Step ansible` or `-Step terraform` runs one part only.

## Use it

| What | Where | Login |
|---|---|---|
| Sunstone portal | http://10.10.0.10:2616/fireedge/sunstone | `oneadmin`, password in `~/.molnlab/secrets.env` on fe01 |
| Researcher accounts | same portal | `terraform output -json researcher_logins` in `~/molnlab/terraform` on fe01 |
| Ceph dashboard | https://10.10.0.11:8443 | `admin`, password in `~/.molnlab/secrets.env` on fe01 |
| SSH to any lab host | `ssh -i $env:USERPROFILE\.molnlab\molnlab_ed25519 molnadmin@10.10.0.1x` | key only, no passwords |

Researchers add their SSH public key under their user settings in Sunstone, then start
**Ubuntu-server (liten)** or **Analysserver (JupyterLab)**. A JupyterLab server answers on
`http://<vm-ip>:8888` a few minutes after boot. The token is in `~/jupyter-token.txt` in the VM
(`ssh ubuntu@<vm-ip>`).

## Redundancy test (demo)

1. Start a VM from the portal and write a file in it.
2. Turn off one node: `Stop-VM node03 -TurnOff`.
3. `ceph -s` on node01 shows `HEALTH_WARN` with 2 of 3 OSDs up, and the data is still readable and writable.
4. Start node03 again: Ceph recovers by itself and returns to `HEALTH_OK`.

## Lab vs. production

The lab runs all servers as nested VMs on one Windows PC, with small RAM sizes and a NAT
network. At the customer it would be three physical servers with redundant power and network.
These differences belong in the "Antaganden" document.
