# Optional: a small AKS cluster so one Argo CD (on EKS) manages two clouds.
#   cd infra/aks && terraform init && terraform apply     (run `az login` first)
#   terraform destroy                                      when done
# State is local (this folder) to keep the Azure part simple.

terraform {
  required_version = ">= 1.10"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.0" }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

variable "subscription_id" { type = string }

variable "location" {
  type    = string
  default = "eastus"
}

resource "azurerm_resource_group" "this" {
  name     = "vetcare-aks"
  location = var.location
}

resource "azurerm_kubernetes_cluster" "this" {
  name                = "vetcare-aks"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  dns_prefix          = "vetcare"
  sku_tier            = "Free"

  default_node_pool {
    name       = "system"
    node_count = 2
    vm_size    = "Standard_D2s_v5"
  }

  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin = "azure"
    network_policy = "azure"
  }
}

output "get_credentials" {
  value = "az aks get-credentials -g ${azurerm_resource_group.this.name} -n ${azurerm_kubernetes_cluster.this.name} --context vetcare-aks"
}
