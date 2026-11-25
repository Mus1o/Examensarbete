output "sunstone_url" {
  description = "Self-service portal."
  value       = var.sunstone_url
}

output "templates" {
  description = "VM templates researchers can launch."
  value       = { for k, t in opennebula_template.catalogue : t.name => t.id }
}

output "researcher_logins" {
  description = "Portal accounts. Show with: terraform output -json researcher_logins"
  value = {
    for name, group in var.researchers : name => {
      group    = group
      password = random_password.researcher[name].result
    }
  }
  sensitive = true
}
