# Weeks 3-4: one zonal GKE cluster with one L4 node (on-demand; since 2026-12-04 across 3 zones).
# Approved at the planning gate on 2026-12-02, option A: about $0.46/hour with everything running. terraform destroy every evening.

locals {
  labels = {
    lab        = "llmops"
    managed-by = "terraform"
    lifecycle  = "destroy-nightly"
  }
}

# --- Dedicated network ---
# Not the default one: it has firewall rules that open SSH and RDP to the whole world. Here there are no inbound rules from outside.
resource "google_compute_network" "vpc" {
  name                    = "${var.cluster_name}-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "nodes" {
  name                     = "${var.cluster_name}-nodes"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = "10.10.0.0/24"
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = "10.20.0.0/16"
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = "10.30.0.0/20"
  }
}

# --- Node service account with minimal permissions ---
# Without this, nodes run as the default Compute service account, which has Editor on the whole project.
resource "google_service_account" "nodes" {
  account_id   = "${var.cluster_name}-nodes"
  display_name = "GKE nodes, llmops lab (minimal)"
}

resource "google_project_iam_member" "nodes" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount" # Write logs and metrics, nothing more
  member  = "serviceAccount:${google_service_account.nodes.email}"
}

# --- The cluster ---
resource "google_container_cluster" "lab" {
  name     = var.cluster_name
  location = var.zone # Zonal, not regional: the management fee ($0.10/hour) is covered by the free credit

  network    = google_compute_network.vpc.id
  subnetwork = google_compute_subnetwork.nodes.id

  # No initial_node_count and no node_config: since 1.36.4-gke.1469000, GKE doesn't create a default pool.
  # (The old way, remove_default_node_pool, is deprecated in provider 8.12.) Both pools are defined below.
  deletion_protection = false # Otherwise terraform destroy fails at the end of the evening

  release_channel {
    channel = "REGULAR"
  }

  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # The control plane is open only to my IP.
  master_authorized_networks_config {
    cidr_blocks {
      cidr_block   = var.authorized_cidr
      display_name = "lab laptop"
    }
    gcp_public_cidrs_access_enabled = false
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # System logs and metrics only. Managed Prometheus is off because it bills per sample.
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS"]
  }
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false
    }
  }

  # No LoadBalancer: access is via port-forward only.
  addons_config {
    http_load_balancing {
      disabled = true
    }
  }

  resource_labels = local.labels
}

# --- Small node for GKE system services ---
# GKE taints GPU nodes, so kube-dns and friends won't run there. They need their own node.
resource "google_container_node_pool" "system" {
  name       = "system"
  cluster    = google_container_cluster.lab.id
  location   = var.zone
  node_count = 1

  node_config {
    machine_type    = "e2-medium"
    spot            = true
    disk_type       = "pd-standard"
    disk_size_gb    = 30
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    labels          = local.labels

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot = true
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }
}

# --- GPU node: g2-standard-4 with one L4 ---
# 2026-12-04: allowed to come up in any of the 3 zones that have L4, because zone a hit STOCKOUT twice.
# Starts at 0 nodes: apply doesn't hang on a stockout, and the autoscaler adds a node only when a pod requests a GPU.
# total_max_node_count = 1 and location_policy = ANY: at most one GPU, in the first zone with a free card.
resource "google_container_node_pool" "gpu" {
  name               = "l4"
  cluster            = google_container_cluster.lab.id
  location           = var.zone
  node_locations     = var.gpu_zones
  initial_node_count = 0

  autoscaling {
    total_min_node_count = 0
    total_max_node_count = 1
    location_policy      = "ANY"
  }

  node_config {
    machine_type    = "g2-standard-4"
    spot            = var.gpu_spot
    disk_type       = "pd-balanced"
    disk_size_gb    = var.gpu_disk_gb
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    labels          = merge(local.labels, { pool = "l4" })

    guest_accelerator {
      type  = "nvidia-l4"
      count = 1
      gpu_driver_installation_config {
        gpu_driver_version = "LATEST" # GKE installs the driver itself
      }
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot = true
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }
}

# --- Fallback: n1-standard-4 with one T4 ---
# 2026-12-04: no L4 available in us-central1 or Mumbai. I approved T4 as a fallback ($0.638/hour in Mumbai vs $0.736 for L4).
# Also starts at 0. The autoscaler takes whatever is free first, and the GPUS_ALL_REGIONS = 1 quota guarantees at most one GPU.
resource "google_container_node_pool" "gpu_t4" {
  name               = "t4"
  cluster            = google_container_cluster.lab.id
  location           = var.zone
  node_locations     = var.t4_zones
  initial_node_count = 0

  autoscaling {
    total_min_node_count = 0
    total_max_node_count = 1
    location_policy      = "ANY"
  }

  node_config {
    machine_type    = "n1-standard-4"
    spot            = var.gpu_spot
    disk_type       = "pd-balanced"
    disk_size_gb    = var.gpu_disk_gb
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    labels          = merge(local.labels, { pool = "t4" })

    guest_accelerator {
      type  = "nvidia-tesla-t4"
      count = 1
      gpu_driver_installation_config {
        gpu_driver_version = "LATEST"
      }
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot = true
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }
}

# --- Another fallback: spot L4 ---
# 2026-12-04, 17:29: capacity advice gave spot in Mumbai a score of 0.9 (asia-south1-b, estimatedUptime 600s), while on-demand failed in every zone.
# I approved it (option A): $0.391/hour, and Google can reclaim it. Good enough for nvidia-smi.
resource "google_container_node_pool" "gpu_l4_spot" {
  name               = "l4-spot"
  cluster            = google_container_cluster.lab.id
  location           = var.zone
  node_locations     = var.gpu_zones
  initial_node_count = 0

  autoscaling {
    total_min_node_count = 0
    total_max_node_count = 1
    location_policy      = "ANY"
  }

  node_config {
    machine_type    = "g2-standard-4"
    spot            = true
    disk_type       = "pd-balanced"
    disk_size_gb    = var.gpu_disk_gb
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    labels          = merge(local.labels, { pool = "l4-spot" })

    guest_accelerator {
      type  = "nvidia-l4"
      count = 1
      gpu_driver_installation_config {
        gpu_driver_version = "LATEST"
      }
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot = true
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }
}
