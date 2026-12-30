module "wrapper" {
  source = "../"

  for_each = var.items

  create                            = try(each.value.create, var.defaults.create, true)
  create_dlq                        = try(each.value.create_dlq, var.defaults.create_dlq, false)
  create_dlq_alarm                  = try(each.value.create_dlq_alarm, var.defaults.create_dlq_alarm, false)
  dlq_alarm_actions                 = try(each.value.dlq_alarm_actions, var.defaults.dlq_alarm_actions, [])
  dlq_alarm_evaluation_periods      = try(each.value.dlq_alarm_evaluation_periods, var.defaults.dlq_alarm_evaluation_periods, 1)
  dlq_alarm_ok_actions              = try(each.value.dlq_alarm_ok_actions, var.defaults.dlq_alarm_ok_actions, [])
  dlq_alarm_period                  = try(each.value.dlq_alarm_period, var.defaults.dlq_alarm_period, 60)
  dlq_alarm_threshold               = try(each.value.dlq_alarm_threshold, var.defaults.dlq_alarm_threshold, 0)
  dlq_alarm_warm_up_configuration   = try(each.value.dlq_alarm_warm_up_configuration, var.defaults.dlq_alarm_warm_up_configuration, null)
  dlq_redrive_allow_policy          = try(each.value.dlq_redrive_allow_policy, var.defaults.dlq_redrive_allow_policy, {})
  dlq_tags                          = try(each.value.dlq_tags, var.defaults.dlq_tags, {})
  region                            = try(each.value.region, var.defaults.region, null)
  source_dlq_queue_policy_documents = try(each.value.source_dlq_queue_policy_documents, var.defaults.source_dlq_queue_policy_documents, [])
  source_queue_policy_documents     = try(each.value.source_queue_policy_documents, var.defaults.source_queue_policy_documents, [])
  tags                              = try(each.value.tags, var.defaults.tags, {})
}
