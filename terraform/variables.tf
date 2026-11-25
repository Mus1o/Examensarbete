variable "one_endpoint" {
  description = "OpenNebula XML-RPC API (Terraform runs on fe01)."
  type        = string
  default     = "http://127.0.0.1:2633/RPC2"
}

variable "one_admin_password" {
  description = "oneadmin password. Set by scripts/deploy.sh through TF_VAR_one_admin_password."
  type        = string
  sensitive   = true
}

variable "sunstone_url" {
  description = "Address researchers open in the browser."
  type        = string
  default     = "http://10.10.0.10:2616/fireedge/sunstone"
}

variable "image_datastore_name" {
  description = "Ceph image datastore created by Ansible."
  type        = string
  default     = "ceph_images"
}

variable "system_datastore_name" {
  description = "Ceph system datastore created by Ansible."
  type        = string
  default     = "ceph_system"
}

variable "ubuntu_image_url" {
  description = "Ubuntu 24.04 minimal cloud image (has cloud-init, which reads the OpenNebula context)."
  type        = string
  default     = "https://cloud-images.ubuntu.com/minimal/releases/noble/release/ubuntu-24.04-minimal-cloudimg-amd64.img"
}

variable "network" {
  description = "Bridged network for research VMs. br0 exists on every node (set up at install)."
  type = object({
    bridge          = string
    network_address = string
    network_mask    = string
    gateway         = string
    dns             = string
    first_ip        = string
    size            = number
  })
  default = {
    bridge          = "br0"
    network_address = "10.10.0.0"
    network_mask    = "255.255.255.0"
    gateway         = "10.10.0.1"
    dns             = "1.1.1.1 9.9.9.9"
    first_ip        = "10.10.0.100"
    size            = 100
  }
}

variable "research_groups" {
  description = "Research groups and their resource quotas (memory in MB)."
  type = map(object({
    max_vms            = number
    max_running_vms    = number
    max_running_cpu    = number
    max_running_memory = number
  }))
  default = {
    biologi = {
      max_vms            = 6
      max_running_vms    = 3
      max_running_cpu    = 3
      max_running_memory = 4096
    }
    dataanalys = {
      max_vms            = 6
      max_running_vms    = 3
      max_running_cpu    = 3
      max_running_memory = 4096
    }
  }
}

variable "researchers" {
  description = "Portal accounts: user name => research group (fictional people)."
  type        = map(string)
  default = {
    "lisa.berg"   = "biologi"
    "amir.nasser" = "dataanalys"
  }

}
