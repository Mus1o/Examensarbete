# Self-service catalogue for Nordljus Forskningsinstitut:
# research groups with quotas, researcher accounts, one shared network,
# a base image and two ready-made VM templates researchers launch from Sunstone.

data "opennebula_datastore" "images" {
  name = var.image_datastore_name
}

# ---------------------------------------------------------------- groups & users

resource "opennebula_group" "research" {
  for_each = var.research_groups
  name     = each.key
}

resource "opennebula_group_quotas" "research_vm" {
  for_each = var.research_groups
  group_id = opennebula_group.research[each.key].id

  vm {
    vms            = each.value.max_vms
    running_vms    = each.value.max_running_vms
    running_cpu    = each.value.max_running_cpu
    running_memory = each.value.max_running_memory
  }
}

# Groups made through the API get no rights of their own (the CLI and Sunstone add
# this rule for you). Without it researchers could not create VMs in the portal.
resource "opennebula_acl" "research_create" {
  for_each = var.research_groups
  user     = "@${opennebula_group.research[each.key].id}"
  resource = "VM+IMAGE+TEMPLATE+DOCUMENT+SECGROUP+VMGROUP/*"
  rights   = "CREATE"
  zone     = "#0"
}

resource "random_password" "researcher" {
  for_each = var.researchers
  length   = 16
  special  = false
}

resource "opennebula_user" "researcher" {
  for_each      = var.researchers
  name          = each.key
  password      = random_password.researcher[each.key].result
  auth_driver   = "core"
  primary_group = opennebula_group.research[each.value].id

  # Researchers add their own SSH key in Sunstone, and OpenNebula fills in usage
  # counters (quotas) once they start VMs. Terraform must not reset either.
  lifecycle {
    ignore_changes = [ssh_public_key, quotas]
  }
}

# ---------------------------------------------------------------- network

# Permissions "604": oneadmin manages, every other user may use.
resource "opennebula_virtual_network" "research" {
  name            = "forskningsnat"
  description     = "Network for research VMs (bridged to the lab LAN, NAT to the internet)"
  type            = "bridge"
  bridge          = var.network.bridge
  network_address = var.network.network_address
  network_mask    = var.network.network_mask
  gateway         = var.network.gateway
  dns             = var.network.dns
  permissions     = "604"
  cluster_ids     = [0]
  security_groups = [0]

  ar {
    ar_type = "IP4"
    ip4     = var.network.first_ip
    size    = var.network.size
  }
}

# ---------------------------------------------------------------- image

locals {
  # Ansible writes the checksum of the prepared image next to it (roles/vm_image).
  # The file is missing only where Ansible has not run, such as in CI.
  image_checksum_file = "${var.ubuntu_image_path}.sha256"
  image_checksum      = fileexists(local.image_checksum_file) ? trimspace(file(local.image_checksum_file)) : "none"
  image_version       = substr(local.image_checksum, 0, 8)
}

# Changes when Ansible prepares a new image, and makes Terraform replace the image.
resource "terraform_data" "image_fingerprint" {
  input = local.image_checksum
}

# The Ceph datastore converts the prepared qcow2 file to a raw RBD image.
# On a new image Terraform first creates it and the templates that use it, then
# deletes the old one. OpenNebula does not delete an image that running VMs use:
# then the deploy stops with "Cannot delete image", new VMs already get the new
# image, and the next deploy deletes the old one once those VMs are terminated.
resource "opennebula_image" "ubuntu" {
  name         = "Ubuntu 24.04 minimal (${local.image_version})"
  description  = "Ubuntu 24.04 LTS minimal cloud image, prepared for OpenNebula (sha256 ${local.image_version})"
  datastore_id = data.opennebula_datastore.images.id
  path         = var.ubuntu_image_path
  type         = "OS"
  dev_prefix   = "vd"
  driver       = "raw"
  persistent   = false
  permissions  = "604"

  lifecycle {
    create_before_destroy = true
    replace_triggered_by  = [terraform_data.image_fingerprint]
  }
}

# ---------------------------------------------------------------- templates

locals {
  # Every VM lands on Ceph so it survives the loss of a node.
  ceph_ds_requirement = "NAME = \"${var.system_datastore_name}\""

  # Give VMs the node's real CPU. QEMU's default model lacks SSE4.2 (x86-64-v2),
  # which current NumPy and pandas wheels require. All nodes have the same CPU,
  # so live migration still works.
  vm_cpu_model = "host-passthrough"

  base_context = {
    NETWORK           = "YES"
    SET_HOSTNAME      = "$NAME"
    SSH_PUBLIC_KEY    = "$USER[SSH_PUBLIC_KEY]"
    USERDATA_ENCODING = "base64"
  }

  vm_templates = {
    base = {
      name        = "Ubuntu-server (liten)"
      description = "Tom Ubuntu 24.04-server: 1 vCPU, 1 GB RAM, 10 GB disk."
      vcpu        = 1
      memory      = 1024
      disk_mb     = 10240
      user_data   = file("${path.module}/cloud-init/base.yaml")
    }
    analysis = {
      name        = "Analysserver (JupyterLab)"
      description = "Ubuntu 24.04 med JupyterLab, pandas, NumPy, SciPy och matplotlib, redo på port 8888: 2 vCPU, 2 GB RAM, 10 GB disk."
      vcpu        = 2
      memory      = 2048
      disk_mb     = 10240
      user_data   = file("${path.module}/cloud-init/jupyterlab.yaml")
    }
  }
}

# The OpenNebula provider (1.5) does not apply changes to the blocks of an existing
# template (disk, cpumodel ...). This fingerprint of everything a template is built
# from makes Terraform replace the template instead. VMs already running are not touched.
resource "terraform_data" "template_fingerprint" {
  for_each = local.vm_templates

  input = sha256(jsonencode({
    template   = each.value
    context    = local.base_context
    cpu_model  = local.vm_cpu_model
    datastore  = local.ceph_ds_requirement
    image_id   = opennebula_image.ubuntu.id
    network_id = opennebula_virtual_network.research.id
  }))
}

resource "opennebula_template" "catalogue" {
  for_each = local.vm_templates

  name                  = each.value.name
  description           = each.value.description
  cpu                   = each.value.vcpu
  vcpu                  = each.value.vcpu
  memory                = each.value.memory
  permissions           = "604"
  sched_ds_requirements = local.ceph_ds_requirement

  context = merge(local.base_context, {
    USER_DATA = base64encode(each.value.user_data)
  })

  os {
    arch = "x86_64"
    boot = "disk0"
  }

  cpumodel {
    model = local.vm_cpu_model
  }

  graphics {
    type   = "VNC"
    listen = "0.0.0.0"
  }

  disk {
    image_id = opennebula_image.ubuntu.id
    size     = each.value.disk_mb
  }

  nic {
    network_id = opennebula_virtual_network.research.id
    model      = "virtio"
  }

  features {
    guest_agent = "YES"
  }

  lifecycle {
    replace_triggered_by = [terraform_data.template_fingerprint[each.key]]
  }
}
