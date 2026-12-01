resource "azurerm_storage_account" "sa" {
    for_each = var.xyz
    name = each.value.name
    resource_group_name = each.value.rg_name
    location = each.value.location
    account_tier = "Standard"
    account_replication_type = "LRS"
  
}