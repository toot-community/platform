locals {
  phanpy_pages_domain       = "phanpy.toot.community"
  phanpy_pages_project_name = "toot-community-phanpy"
}

resource "cloudflare_pages_project" "phanpy" {
  account_id        = var.cloudflare_account_id
  name              = local.phanpy_pages_project_name
  production_branch = "main"

  lifecycle {
    prevent_destroy = true
  }
}

# DNS for toot.community is intentionally not managed by this OpenTofu root.
# This resource only associates the existing hostname with the Pages project.
resource "cloudflare_pages_domain" "phanpy" {
  account_id   = var.cloudflare_account_id
  project_name = cloudflare_pages_project.phanpy.name
  name         = local.phanpy_pages_domain

  lifecycle {
    prevent_destroy = true
  }
}

output "phanpy_pages" {
  description = "Cloudflare Pages project and intentionally unmanaged DNS target for Phanpy."
  value = {
    domain     = local.phanpy_pages_domain
    dns_target = "${local.phanpy_pages_project_name}.pages.dev"
    project    = cloudflare_pages_project.phanpy.name
  }
}
