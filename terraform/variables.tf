variable "environment" {
  description = "Environment name."
  type        = string

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production."
  }
}

variable "region" {
  type    = string
  default = "ap-southeast-1"
}

variable "instance_type" {
  description = "x86_64 instance type."
  type        = string
  default     = "t3.micro"
}

variable "app_image" {
  description = "Image for the first start, for example ghcr.io/owner/repo:1.0.3."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9./_-]+:[A-Za-z0-9._-]+$", var.app_image)) && !endswith(var.app_image, ":latest")
    error_message = "app_image must have an explicit tag other than latest."
  }
}

variable "allowed_http_cidrs" {
  description = "CIDR blocks that may reach the app on port 80."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention."
  type        = number
  default     = 7
}

variable "github_owner" {
  type = string
}

variable "github_owner_id" {
  description = "Numeric ID of the repository owner."
  type        = number
}

variable "github_repo" {
  type = string
}

variable "github_repo_id" {
  description = "Numeric ID of the repository."
  type        = number
}
