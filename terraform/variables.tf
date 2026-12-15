# DONE FOR YOU: the region. verify-teardown.sh reads it from here, so set it only here.
# Add your own variables below (for example, the address that may SSH in).
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "my_ip" {
  description = "My public IP address for SSH access"
  type        = string
  default     = "92.211.1.74/32"
}
