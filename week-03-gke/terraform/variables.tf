variable "project_id" {
  description = "Lab project. Never work in the active project."
  type        = string
  default     = "hazav-ai-infra-lab"

  validation {
    condition     = var.project_id == "hazav-ai-infra-lab"
    error_message = "Only the lab project hazav-ai-infra-lab is allowed."
  }
}

variable "region" {
  description = "Since 2026-12-04 Mumbai: us-central1 had no L4 available in any of its 3 zones (3 rounds, out of resources). NVIDIA_L4_GPUS quota = 1 here too. g2-standard-4: $0.736/hour vs $0.707."
  type        = string
  default     = "asia-south1"
}

variable "zone" {
  description = "One zonal cluster, so the management fee is covered by the GKE free credit. L4 exists in a, b and c (also in asia-south1, checked 2026-12-04)."
  type        = string
  default     = "asia-south1-a"
}

variable "cluster_name" {
  type    = string
  default = "llmops-lab"
}

variable "authorized_cidr" {
  description = "Only this address can reach the control plane. Comes from tf.sh at runtime and is never saved to a file (the repo is public)."
  type        = string

  validation {
    condition     = can(regex("^\\d+\\.\\d+\\.\\d+\\.\\d+/32$", var.authorized_cidr))
    error_message = "authorized_cidr must be a single IPv4 address, like 1.2.3.4/32."
  }
}

variable "gpu_spot" {
  description = "true = spot ($0.42/hour, Google can reclaim it). false = on-demand ($0.71/hour). On 2026-12-02 the spot node was reclaimed after 2.5 minutes and us-central1-a stayed out of spot L4, so I chose on-demand; since 2026-12-04 it's the default."
  type        = bool
  default     = false
}

variable "gpu_zones" {
  description = "Zones where the GPU node may come up. L4 exists in all three (checked with accelerator-types list on 2026-12-04). The zonal and global quota is 1, so only one ever comes up."
  type        = list(string)
  default     = ["asia-south1-a", "asia-south1-b", "asia-south1-c"]
}

variable "gpu_disk_gb" {
  description = "Boot disk of the GPU node: the vLLM image and model weights live on it. G2 doesn't support pd-standard."
  type        = number
  default     = 100
}

variable "t4_zones" {
  description = "Zones for the fallback pool. In Mumbai, T4 exists only in a and b (checked with accelerator-types list on 2026-12-04). NVIDIA_T4_GPUS quota = 1."
  type        = list(string)
  default     = ["asia-south1-a", "asia-south1-b"]
}
