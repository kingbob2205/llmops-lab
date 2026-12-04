terraform {
  required_version = ">= 1.9"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone

  # ADC on my laptop is set with the active project as quota project.
  # These two lines force every call to be billed to the lab project only.
  billing_project       = var.project_id
  user_project_override = true
}
