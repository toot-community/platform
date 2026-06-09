locals {
  secret_paths = var.secret_paths == null ? ["${var.app_name}/*"] : var.secret_paths
}

resource "vault_policy" "this" {
  name = "${var.app_name}-readonly"

  policy = <<-EOT
    %{ for secret_path in local.secret_paths ~}
    path "${var.kv_mount_path}/data/${secret_path}" {
      capabilities = ["read"]
    }

    path "${var.kv_mount_path}/metadata/${secret_path}" {
      capabilities = ["read", "list"]
    }
    %{ endfor ~}
  EOT
}

resource "vault_kubernetes_auth_backend_role" "this" {
  backend                          = var.auth_backend_path
  role_name                        = var.app_name
  audience                         = var.audience
  bound_service_account_names      = [var.service_account]
  bound_service_account_namespaces = [var.namespace]
  token_ttl                        = var.token_ttl
  token_policies                   = [vault_policy.this.name]
}
