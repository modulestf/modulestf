variable "create" {
  description = "Whether to create SQS queue"
  type        = bool
  default     = true
}

variable "region" {
  description = "Region where the resource(s) will be managed. Defaults to the Region set in the provider configuration"
  type        = string
  default     = null
}

variable "tags" {
  description = "A mapping of tags to assign to all resources"
  type        = map(string)
  default     = {}
}

variable "create_dlq" {
  description = "Determines whether to create SQS dead letter queue"
  type        = bool
  default     = false
}

variable "dlq_redrive_allow_policy" {
  description = "The JSON policy to set up the Dead Letter Queue redrive permission, see AWS docs"
  type        = any
  default     = {}
}

variable "dlq_tags" {
  description = "A mapping of additional tags to assign to the dead letter queue"
  type        = map(string)
  default     = {}
}

variable "create_dlq_alarm" {
  description = "Determines whether to create a CloudWatch alarm on the number of visible messages in the dead letter queue"
  type        = bool
  default     = false
}

variable "dlq_alarm_actions" {
  description = "List of ARNs to notify when the dead letter queue alarm goes into the `ALARM` state"
  type        = list(string)
  default     = []
}

variable "dlq_alarm_evaluation_periods" {
  description = "The number of periods over which the dead letter queue metric is compared to the threshold"
  type        = number
  default     = 1
}

variable "dlq_alarm_ok_actions" {
  description = "List of ARNs to notify when the dead letter queue alarm returns to the `OK` state"
  type        = list(string)
  default     = []
}

variable "dlq_alarm_period" {
  description = "The period in seconds over which the dead letter queue metric is evaluated"
  type        = number
  default     = 60
}

variable "dlq_alarm_threshold" {
  description = "The alarm goes into the `ALARM` state when the dead letter queue holds more visible messages than this number"
  type        = number
  default     = 0
}

variable "dlq_alarm_warm_up_configuration" {
  description = "Warm-up period of the dead letter queue alarm after it is created or updated"
  type = object({
    only_start_evaluating_after_warm_up_period_ends = optional(bool)
    warm_up_period_duration_in_minutes              = number
  })
  default = null
}
