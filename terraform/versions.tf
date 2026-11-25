terraform {
  required_version = ">= 1.6"

  required_providers {
    opennebula = {
      source  = "OpenNebula/opennebula"
      version = "~> 1.5"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # The state file path is given at init time by scripts/deploy.sh
  # (~/.molnlab/terraform.tfstate on fe01), so it survives redeploys of the code.
  backend "local" {}
}

provider "opennebula" {
  endpoint = var.one_endpoint
  username = "oneadmin"
  password = var.one_admin_password
}
