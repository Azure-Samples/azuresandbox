terraform {
  required_version = "~> 1.17.2"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.15.0"
    }

    time = {
      source  = "hashicorp/time"
      version = "~> 0.14.2"
    }
  }
}
