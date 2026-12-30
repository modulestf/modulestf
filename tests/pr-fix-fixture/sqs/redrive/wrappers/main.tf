module "wrapper" {
  source = "../"

  for_each = var.items

  create                            = try(each.value.create, var.defaults.create, true)
  create_dlq                        = try(each.value.create_dlq, var.defaults.create_dlq, false)
  dlq_redrive_allow_policy          = try(each.value.dlq_redrive_allow_policy, var.defaults.dlq_redrive_allow_policy, {})
  dlq_redrive_permission            = try(each.value.dlq_redrive_permission, var.defaults.dlq_redrive_permission, "byQueue")
  dlq_tags                          = try(each.value.dlq_tags, var.defaults.dlq_tags, {})
  region                            = try(each.value.region, var.defaults.region, null)
  source_dlq_queue_policy_documents = try(each.value.source_dlq_queue_policy_documents, var.defaults.source_dlq_queue_policy_documents, [])
  source_queue_policy_documents     = try(each.value.source_queue_policy_documents, var.defaults.source_queue_policy_documents, [])
  tags                              = try(each.value.tags, var.defaults.tags, {})
}
