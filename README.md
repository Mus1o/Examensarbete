# MolnLab: an automated private cloud

Degree project (Examensarbete, ITINF25, Nackademin), Case 2: "Automatisera ett litet moln".
Molnbyggarna AB builds a private cloud for the fictional customer **Nordljus Forskningsinstitut**.

| Requirement | Solution |
|---|---|
| Redundant storage | **Ceph** on three nodes. All data is stored 3 times, so one node can fail without data loss. |
| Self-service portal | **OpenNebula Sunstone**. Researchers start their own VMs from ready-made templates, within a quota. |
| Automation | **PowerShell** builds the Hyper-V lab, **Ansible** installs Ceph and OpenNebula, **Terraform** creates users, groups and templates, **cloud-init** sets up each new VM. |

## The lab

| VM | IP | Role |
|---|---|---|
| fe01 | 10.10.0.10 | OpenNebula and the portal. Runs Ansible and Terraform. |
| node01-03 | 10.10.0.11-13 | KVM hosts and Ceph storage |
| Research VMs | 10.10.0.100-199 | Created by researchers in the portal |

Ceph copies data between the nodes on a separate network, 10.10.1.0/24.

## Folders

| Folder | Contents |
|---|---|
| `scripts/windows/` | Builds, deploys and removes the lab from Windows |
| `scripts/deploy.sh` | Runs Ansible and Terraform on fe01 |
| `ansible/` | Installs Ceph, OpenNebula and the VM image |
| `terraform/` | Groups, quotas, users, network and VM templates |
| `.github/workflows/` | Checks the code on every push |

## Requirements

- Windows 10/11 Pro or Windows Server with Hyper-V
- 32 GB RAM and about 100 GB free disk
- Git and the OpenSSH client (included in Windows)

## Build the lab

Run in an **administrator** PowerShell:

```powershell
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All   # once, then restart
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned                        # once

git clone https://github.com/Mus1o/Examensarbete.git
cd Examensarbete
.\scripts\windows\New-MolnLab.ps1        # creates the VMs and installs Ubuntu
.\scripts\windows\Invoke-MolnDeploy.ps1  # installs Ceph, OpenNebula and the portal (20-40 min)
```

All steps can be run again safely. To run one part only, use `-Step ansible` or `-Step terraform`.

## Log in

| What | Address | User |
|---|---|---|
| Portal | http://10.10.0.10:2616/fireedge/sunstone | `oneadmin` or a researcher |
| Ceph dashboard | https://10.10.0.11:8443 | `admin` |
| SSH | `ssh -i $env:USERPROFILE\.molnlab\molnlab_ed25519 molnadmin@10.10.0.10` | `molnadmin` (key only) |

Passwords are created on the first deploy and are only stored on fe01:

```bash
cat ~/.molnlab/secrets.env
cd ~/molnlab/terraform && terraform output -json researcher_logins
```

## For researchers

1. Log in to the portal.
2. Add your SSH public key once, under your user settings > **Authentication**.
3. Go to **Instances > VMs**, click **+ Create** and choose a template:
   - **Ubuntu-server (liten)**: 1 vCPU, 1 GB RAM
   - **Analysserver (JupyterLab)**: 2 vCPU, 2 GB RAM, Python with pandas, NumPy and matplotlib
4. Connect with `ssh ubuntu@<vm-ip>`.
5. JupyterLab: wait about 5 minutes, run `cat ~/jupyter-token.txt` and open `http://<vm-ip>:8888`.
6. When you are done: **Power off** keeps the VM, **Terminate** deletes it.

Each group may have 6 VMs, of which 3 running.

## For administrators

Everything is changed in code, then applied with:

```powershell
.\scripts\windows\Invoke-MolnDeploy.ps1 -Step terraform
```

| Change | File |
|---|---|
| Add or remove a user | `researchers` in `terraform/variables.tf` |
| Add a group or change a quota | `research_groups` in `terraform/variables.tf` |
| Add a VM template | `vm_templates` in `terraform/main.tf` and a file in `terraform/cloud-init/` |
| Change IPs or VM sizes | `scripts/windows/MolnLab.Config.ps1` and `ansible/inventory/hosts.yml` |

## Check that it works

| Check | Command | Expected |
|---|---|---|
| Ceph (on a node) | `sudo ceph -s` | `HEALTH_OK` |
| KVM hosts (on fe01) | `sudo -u oneadmin onehost list` | node01-03 `on` |
| VMs (on fe01) | `sudo -u oneadmin onevm list` | `runn` |

## Redundancy demo

1. Start a VM in the portal and write a file in it: `echo test > ~/demo.txt`.
2. Turn off a node the VM does not run on: `Stop-VM node03 -TurnOff`.
3. `sudo ceph -s` shows `HEALTH_WARN`, but the file can still be read and written.
4. Start the node again: `Start-VM node03`. Ceph returns to `HEALTH_OK` by itself.

## Stop and remove

```powershell
Stop-VM node03, node02, node01, fe01     # pause
Start-VM fe01, node01, node02, node03    # start again
.\scripts\windows\Remove-MolnLab.ps1     # delete the lab (add -IncludeNetwork to remove the network too)
```

## Troubleshooting

| Problem | Fix |
|---|---|
| `Could not create NAT` | Docker or WSL may use one. Run `wsl --shutdown` or remove it with `Remove-NetNat`. |
| Not enough memory | Close other programs, or lower `MemoryGB` in `MolnLab.Config.ps1`. |
| The install hangs at "Continue with autoinstall?" | Run `.\scripts\windows\Confirm-Autoinstall.ps1 -Name <vm>`. |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | The lab was rebuilt. Run `ssh-keygen -R <ip>`. |
| A deploy step fails | Fix the cause and run the same step again. |
| A research VM has no IP or SSH | Add your SSH key before creating the VM, then create a new VM. |
| A VM stays `PENDING` | The nodes are out of RAM. Stop another VM. |
| JupyterLab does not answer | It installs at first boot. Wait 5 minutes. |
| `Cannot delete image` | VMs still use the old image. Terminate them and run `-Step terraform` again. |

Logs: `/var/log/one/` on fe01, and `/var/log/cloud-init-output.log` in a research VM.
