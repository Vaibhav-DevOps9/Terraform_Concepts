module "resource_group" {
    source = "../Child_module/azurerm_resource_group"
    abc = var.abc 
}

module "storage_account" {
    source = "../Child_module/azurerm_storage_account"
    xyz = var.xyz
    depends_on = [module.resource_group] 
}

module "blob_storage" {
    source = "../Child_module/azurerm_blob_storage"
    xyz = var.xyz
    depends_on = [module.storage_account , module.resource_group] 
}