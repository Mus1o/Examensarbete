# MolnLab: an automated private cloud

Degree project (Examensarbete, ITINF25, Nackademin), Case 2: "Automatisera ett litet moln".
Molnbyggarna AB builds a private cloud for the fictional customer **Nordljus Forskningsinstitut**.

| Requirement from the case | How it is met |
|---|---|
| Redundant storage | **Ceph** on three nodes, every block stored 3 times (`size 3`, `min_size 2`). One node can fail without data loss or downtime. |
| Self-service portal | **OpenNebula Sunstone**. Researchers log in, pick a ready-made template and start their own VMs within their group's quota. |
| Automatic configuration | **PowerShell** builds the Hyper-V lab and installs Ubuntu unattended, **Ansible** installs Ceph and OpenNebula, **Terraform** creates groups, users, network, image and templates, **cloud-init** configures each new VM at first boot. |

## Contents

1. [Network map](#network-map)
2. [Repository layout](#repository-layout)
3. [Requirements](#requirements)
4. [Prepare the Windows host](#prepare-the-windows-host)
5. [Build the lab](#build-the-lab)
6. [Access](#access)
7. [Researcher guide](#researcher-guide)
8. [Administrator guide](#administrator-guide)
9. [Health checks](#health-checks)
10. [Redundancy test (demo)](#redundancy-test-demo)
11. [Stop, tear down and rebuild](#stop-tear-down-and-rebuild)
12. [Troubleshooting](#troubleshooting)
13. [Lab vs. production](#lab-vs-production)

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
| fe01 | OpenNebula front-end, Sunstone, OneGate, OneFlow, control node | 2 | 3 GB | 25 GB |
| node01-03 | KVM hypervisor, Ceph monitor and OSD (node01-02 also Ceph manager) | 2 | 4.5 GB | 25 GB system + 20 GB OSD |

## Repository layout

| Path | What it does |
|---|---|
| `scripts/windows/MolnLab.Config.ps1` | Lab settings: names, IPs, MACs, sizes |
| `scripts/windows/New-MolnLab.ps1` | Creates switches, NAT, VMs and the unattended Ubuntu install |
| `scripts/windows/Confirm-Autoinstall.ps1` | Types "yes" at the installer's "Continue with autoinstall?" (`New-MolnLab.ps1` calls it by itself; run it by hand only if a VM is stuck) |
| `scripts/windows/Invoke-MolnDeploy.ps1` | Copies the code to fe01 and runs `deploy.sh` there |
| `scripts/windows/Remove-MolnLab.ps1` | Deletes the lab so it can be rebuilt from scratch |
| `scripts/deploy.sh` | On fe01: generates passwords, runs Ansible, then Terraform |
| `ansible/` | Roles `common`, `ceph`, `one_frontend`, `one_node`, `ceph_client`, `one_cloud`, `vm_image`, `tooling` |
| `ansible/roles/vm_image/` | Downloads the Ubuntu 24.04 minimal cloud image on fe01, checks its checksum and prepares it for OpenNebula (`/var/tmp/molnlab/ubuntu-24.04-minimal-one.qcow2`) |
| `terraform/` | Research groups and quotas, researcher accounts, network, image, VM templates |
| `terraform/cloud-init/` | First-boot configuration of the catalogue VMs |
| `.github/workflows/ci.yml` | Lint and validation on every push: ansible-lint, terraform validate, ShellCheck, PSScriptAnalyzer |

## Requirements

- Windows 10/11 Pro or Windows Server with Hyper-V, and nested virtualization support (Intel VT-x or AMD-V)
- 32 GB RAM or more (the lab VMs use 16.5 GB), about 100 GB free disk (the virtual disks grow as they fill, to at most 160 GB), internet access
- Windows OpenSSH client (`ssh`, `scp`, `ssh-keygen`), included in Windows 10/11
- Git, to clone the repository

## Prepare the Windows host

Do this once per PC. Run in an **administrator** PowerShell.

1. Turn on Hyper-V, then restart the PC:
   ```powershell
   Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All
   ```
2. Check that virtualization is on in the BIOS/UEFI. `systeminfo` should list
   "Hyper-V Requirements: A hypervisor has been detected" after the restart.
3. Check that the OpenSSH client is installed:
   ```powershell
   Get-WindowsCapability -Online -Name OpenSSH.Client*
   ```
   If the state is `NotPresent`: `Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0`
4. Allow local scripts to run:
   ```powershell
   Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
   ```
5. Clone the repository and go into it:
   ```powershell
   git clone https://github.com/Mus1o/Examensarbete.git
   cd Examensarbete
   ```
6. Close programs that use a lot of RAM. If Docker Desktop or WSL is running, stop it (see [Troubleshooting](#troubleshooting)).

The lab is stored in `C:\MolnLab`. Use `-LabRoot D:\MolnLab` on `New-MolnLab.ps1` and `Remove-MolnLab.ps1` to put it on another disk.

## Build the lab

Run in an **administrator** PowerShell from the repository root.

1. Create the VMs and install Ubuntu. The script downloads the Ubuntu 24.04 ISO the first time and checks its checksum.
   Use `-IsoPath C:\path\ubuntu-24.04.x-live-server-amd64.iso` if you already have it.
   ```powershell
   .\scripts\windows\New-MolnLab.ps1
   ```
   It also creates the SSH key `%USERPROFILE%\.molnlab\molnlab_ed25519`. Every lab host trusts only this key.
2. After 1-2 minutes each installer asks "Continue with autoinstall?". `New-MolnLab.ps1` types "yes"
   in every VM by itself. If a VM still waits at the question, answer it from a second admin PowerShell:
   ```powershell
   .\scripts\windows\Confirm-Autoinstall.ps1 -Name node02
   ```
   `New-MolnLab.ps1` then waits for the installs (up to 60 minutes, change with `-InstallTimeoutMinutes`),
   ejects the ISOs, boots the systems from disk and checks SSH. It ends with every host answering on SSH.
3. Deploy Ceph, OpenNebula and the service catalogue (takes 20-40 minutes):
   ```powershell
   .\scripts\windows\Invoke-MolnDeploy.ps1
   ```
   At the end it prints the portal address and where the passwords are.

Every step can be re-run safely. `Invoke-MolnDeploy.ps1 -Step ansible` or `-Step terraform` runs one part only.

What the deploy does that is worth knowing:

- **Ceph version.** The Ceph container image follows the installed `ceph-common` package
  (for example `quay.io/ceph/ceph:v19.2.3`), so the client tools can read the cluster's keys.
  Set `ceph_image` in `ansible/group_vars/all/main.yml` to pin another image.
- **Ceph admin on every node.** All three nodes get the `_admin` label, so `ceph -s` works on any node,
  also when node01 is down.
- **VM image.** Ansible downloads the Ubuntu minimal cloud image to fe01 and prepares it so cloud-init
  always reads the OpenNebula context CD: a cloud-init setting (`datasource_list: [ OpenNebula, None ]`)
  and a step before cloud-init that loads the CD driver and waits up to 30 s for the CD.
  The image boots without an initrd, so the CD shows up late; without the wait about every second VM
  booted with no network, hostname or SSH key. Terraform registers the prepared file as the image.
- **Image updates.** When the prepared image changes (new script or new Ubuntu release), Terraform
  creates a new image, named after its checksum, and new templates, then deletes the old image.
  OpenNebula does not delete an image that running VMs use; the deploy then stops with
  `Cannot delete image`, but new VMs already get the new image. Run `-Step terraform` again once those VMs are terminated.
  A lab built before the checksum tracking was added only renames its image on the first run. Replace it once on fe01:
  `cd ~/molnlab/terraform && terraform apply -replace=opennebula_image.ubuntu` (with `TF_VAR_one_admin_password` set as in `scripts/deploy.sh`).
- **CPU model.** The templates use `host-passthrough`, so the VMs see the node's real CPU.
  NumPy 2.5 and later need x86-64-v2 instructions that QEMU's default CPU model lacks.
- **Template changes.** The OpenNebula Terraform provider does not update the disk or CPU blocks of an
  existing template. `main.tf` therefore replaces a template when its content changes. Running VMs are not affected.

## Access

All passwords are generated on the first deploy and stored on fe01 in `~/.molnlab/secrets.env`. They are never written to the repository.

| What | Where | Login |
|---|---|---|
| SSH to any lab host | `ssh -i $env:USERPROFILE\.molnlab\molnlab_ed25519 molnadmin@10.10.0.10` (fe01), `.11`-`.13` (nodes) | key only, no passwords |
| Sunstone portal | http://10.10.0.10:2616/fireedge/sunstone | `oneadmin`, see below |
| Researcher accounts | same portal | see below |
| Ceph dashboard | https://10.10.0.11:8443 (self-signed certificate) | `admin`, see below |

Read the passwords on fe01:

```bash
grep ONE_ADMIN_PASSWORD ~/.molnlab/secrets.env
grep CEPH_DASHBOARD_PASSWORD ~/.molnlab/secrets.env
cd ~/molnlab/terraform && terraform output -json researcher_logins
```

## Researcher guide

This is what a researcher at Nordljus does to get a server, without asking IT.

1. **Log in** at http://10.10.0.10:2616/fireedge/sunstone with your user name and password.
2. **Add your SSH key** (once): open your user settings (user menu, top right), choose
   **Authentication**, paste your public key (the contents of `id_ed25519.pub`) and save.
   No key yet? Run `ssh-keygen -t ed25519` on your own computer.
3. **Start a server**: go to **Instances > VMs**, click **+ Create**, and pick a template:

   | Template | For | Size |
   |---|---|---|
   | Ubuntu-server (liten) | General work, an empty Ubuntu 24.04 server | 1 vCPU, 1 GB RAM, 10 GB disk |
   | Analysserver (JupyterLab) | Data analysis with Python, pandas, NumPy, SciPy, matplotlib | 2 vCPU, 2 GB RAM, 10 GB disk |

   Give it a name and click **Finish**. After about a minute the VM is **RUNNING** and shows its IP (10.10.0.100-199).
4. **Connect**: `ssh ubuntu@<vm-ip>`.
5. **JupyterLab** (analysis template only): wait 3-5 minutes after the first boot while it installs, then
   read the token with `cat ~/jupyter-token.txt` and open `http://<vm-ip>:8888` in the browser.
6. **When you are done**: **Power off** keeps the disk and frees CPU and RAM for others.
   **Terminate** deletes the VM and its disk for good.

Each research group has a quota (by default 6 VMs, of which 3 running, 3 vCPU and 4 GB RAM running).
If the portal refuses to start a VM, the group has reached its quota: stop a VM or ask IT for more.

## Administrator guide

All changes are made in code and applied with Terraform, so the portal always matches the repository.
Edit the files on your PC, commit them, then run `.\scripts\windows\Invoke-MolnDeploy.ps1 -Step terraform`.

### Add a researcher

Add a line to `researchers` in `terraform/variables.tf` (user name = group):

```hcl
default = {
  "lisa.berg"   = "biologi"
  "amir.nasser" = "dataanalys"
  "eva.lind"    = "biologi"
}
```

After the deploy, the new password is in `terraform output -json researcher_logins` on fe01. Give it to the researcher.
Removing the line deletes the account.

### Add a research group or change a quota

Add or edit an entry in `research_groups` in `terraform/variables.tf`. Memory is in MB:

```hcl
kemi = {
  max_vms            = 4
  max_running_vms    = 2
  max_running_cpu    = 2
  max_running_memory = 2048
}
```

### Add a VM template to the catalogue

Add an entry to `local.vm_templates` in `terraform/main.tf` with `name`, `description`, `vcpu`, `memory`,
`disk_mb` and `user_data`, and put its first-boot configuration in a new file in `terraform/cloud-init/`.
Use `base.yaml` or `jupyterlab.yaml` as a starting point.

### Change lab sizes or addresses

Names, IPs, MACs, RAM and disk sizes are in `scripts/windows/MolnLab.Config.ps1`.
The same IPs are in `ansible/inventory/hosts.yml`; keep both files in sync. Size changes need a rebuild
(see [Stop, tear down and rebuild](#stop-tear-down-and-rebuild)).

## Health checks

Run on fe01 (`ssh ... molnadmin@10.10.0.10`) unless another host is named.

| Check | Command | Healthy result |
|---|---|---|
| Ceph cluster (on any node) | `sudo ceph -s` | `HEALTH_OK`, 3 mons, 3 OSDs up and in |
| Ceph pool (on any node) | `sudo ceph osd pool get one size` | `size: 3` |
| KVM hosts | `sudo -u oneadmin onehost list` | node01-03 in state `on` |
| Datastores | `sudo -u oneadmin onedatastore list` | `ceph_system` and `ceph_images` with free space |
| VMs | `sudo -u oneadmin onevm list` | research VMs in state `runn` |
| OpenNebula services | `systemctl status opennebula opennebula-fireedge` | `active (running)` |

## Redundancy test (demo)

1. Start a VM from the portal as a researcher, SSH in and write a file: `echo test > ~/demo.txt`.
2. On node01: `sudo ceph -s` shows `HEALTH_OK`.
3. On the Windows host, turn off one node that does **not** run the demo VM (check in Sunstone which host it is on):
   ```powershell
   Stop-VM node03 -TurnOff
   ```
4. `sudo ceph -s` on node01 now shows `HEALTH_WARN` with 2 of 3 OSDs up.
   In the VM, `cat ~/demo.txt` still works and you can still write new files. No data is lost.
5. Start the node again:
   ```powershell
   Start-VM node03
   ```
   Ceph recovers by itself and returns to `HEALTH_OK` within a few minutes.

## Stop, tear down and rebuild

**Pause the lab** (keeps everything). Shut down the nodes before fe01, start in the opposite order:

```powershell
Stop-VM node03, node02, node01, fe01
Start-VM fe01, node01, node02, node03
```

Ceph shows `HEALTH_WARN` for a minute after start, then returns to `HEALTH_OK`.

**Tear down** (deletes all VMs, disks and the seed ISOs in `C:\MolnLab`; asks for confirmation):

```powershell
.\scripts\windows\Remove-MolnLab.ps1
```

Add `-IncludeNetwork` to also delete the switches and the NAT. The Ubuntu ISO and the SSH key are kept.
The saved host keys of the lab VMs are deleted, so the scripts trust the rebuilt VMs.

**Rebuild from scratch**: tear down, then run the three steps in [Build the lab](#build-the-lab) again.
If you also SSH to the hosts by hand, remove their old keys from your own known_hosts:
`ssh-keygen -R 10.10.0.10` (and `.11`, `.12`, `.13`).

## Troubleshooting

| Problem | Cause and fix |
|---|---|
| `Could not create NAT 10.10.0.0/24` | Windows allows few NAT networks, and Docker Desktop or WSL may own one. List them with `Get-NetNat` and remove unused ones with `Remove-NetNat -Name <name>`, or stop Docker/WSL (`wsl --shutdown`). |
| The VM does not start, "not enough memory" | Close other programs. Or lower `MemoryGB` in `MolnLab.Config.ps1` (nodes need at least 4.5 GB) and rebuild. |
| A VM does not boot the installer, or shows a Secure Boot error | Open the VM console in Hyper-V Manager. The VMs use the `MicrosoftUEFICertificateAuthority` template; rebuild with `Remove-MolnLab.ps1` if it was changed. |
| `New-MolnLab.ps1` waits forever for the install | The installer is waiting for "Continue with autoinstall?". Run `Confirm-Autoinstall.ps1 -Name <vm>`, or type `yes` in the VM console. |
| Ceph commands fail with `Malformed input` | The Ceph image is newer than `ceph-common` on the nodes. Leave `ceph_image` empty so the versions match, remove the cluster (`sudo cephadm rm-cluster --fsid <fsid> --force --zap-osds` on every node) and run `-Step ansible` again. |
| `Install did not finish in 60 minutes` | Open the VM console and read the error. A slow internet connection can need `-InstallTimeoutMinutes 120`. |
| `does not answer on SSH` | Check that the VM is running and has the right IP in its console (`ip a`). Ping `10.10.0.1` from the VM to test the NAT. |
| `Permission denied (publickey)` | Use the lab key: `-i $env:USERPROFILE\.molnlab\molnlab_ed25519`, user `molnadmin`. |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | The lab was rebuilt. Run `ssh-keygen -R <ip>`. |
| Ansible fails on a task | Fix the cause and run `.\scripts\windows\Invoke-MolnDeploy.ps1 -Step ansible` again. Every task can run twice. For more detail, SSH to fe01 and run `cd ~/molnlab/ansible && ansible-playbook site.yml -e @$HOME/.molnlab/secrets.yml -vv`. |
| Ceph waits for OSDs | On node01: `sudo ceph orch device ls`. The 20 GB disk must show as available. If it was used before, rebuild the lab. |
| Terraform fails | Check that OpenNebula answers: `sudo -u oneadmin onehost list` on fe01. Then run `-Step terraform` again. |
| A research VM stays in `PENDING` | No host has enough free RAM, or the hosts are not `on`. Check `onehost list` and stop other VMs. |
| No IP or no SSH in a research VM | The researcher's SSH key must be added in Sunstone **before** the VM is created. Terminate the VM and create a new one. If the VM console shows `ubuntu login:` instead of the VM name, cloud-init missed the context CD: reboot the VM, and check that the image is up to date (`-Step ansible`, then `-Step terraform`). In the VM, `journalctl -b \| grep molnlab:` shows how long it waited for the CD. |
| `Cannot delete image. There are N VMs using it` | The image was updated while VMs still use the old one. New VMs already use the new image. Run `-Step terraform` again once the old VMs are terminated (`sudo -u oneadmin oneimage list` shows which image is in use). |
| A new VM fails right after another was terminated | The group quota still counts the old VM for a few seconds. Wait a minute and try again. |
| JupyterLab does not answer on port 8888 | It installs at first boot. Wait 5 minutes, then check in the VM: `systemctl status jupyterlab` and `sudo cloud-init status --long`. |
| JupyterLab or NumPy fails with an `X86_V2` error | The VM was created from a template without `host-passthrough`. Run `-Step terraform` to replace the templates, then create the VM again. |

Log files:

| Where | Log |
|---|---|
| fe01 | `/var/log/one/oned.log`, `/var/log/one/fireedge.log`, `/var/log/one/<vm-id>.log` |
| node01-03 | `sudo cephadm logs --name <daemon>`, `journalctl -u libvirtd` |
| research VM | `/var/log/cloud-init-output.log` |

## Lab vs. production

The lab runs all servers as nested VMs on one Windows PC, with small RAM sizes and a NAT
network. At the customer it would be three physical servers with redundant power and network.
These differences belong in the "Antaganden" document.
