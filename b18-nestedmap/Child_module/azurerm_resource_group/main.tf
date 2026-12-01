resource "azurerm_resource_group" "rg" {
    for_each = var.abc
  name     = each.value.name
  location = each.value.location
}