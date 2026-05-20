variable "region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "ap-south-1"
}

variable "app_instance_count" {
  description = "Number of app EC2 instances (change this to scale up/down)"
  type        = number
  default     = 3
}

variable "instance_type" {
  description = "EC2 instance type for app servers"
  type        = string
  default     = "t3.micro"
}

variable "db_password" {
  description = "RDS MySQL master password"
  type        = string
  default     = "YourStrongPassword123!"
  sensitive   = true
}

variable "db_username" {
  description = "RDS MySQL master username"
  type        = string
  default     = "admin"
}

variable "db_name" {
  description = "RDS MySQL database name"
  type        = string
  default     = "myappdb"
}

variable "ssh_public_key_path" {
  description = "Path to the SSH public key for app servers"
  type        = string
  default     = "~/.ssh/app-servers-key.pub"
}

variable "ssh_private_key_path" {
  description = "Path to the SSH private key (used in Ansible inventory)"
  type        = string
  default     = "~/.ssh/app-servers-key"
}

