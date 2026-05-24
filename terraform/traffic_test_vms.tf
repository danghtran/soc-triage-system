locals {
  traffic_test_vms_enabled = var.create_minimal_sample_network && var.create_traffic_test_vms
  # Azure NSG rules cannot use "*" in source_address_prefixes; use prefix "Internet" for any public source.
  traffic_test_ssh_source_cidrs = distinct([
    for p in var.traffic_test_vm_ssh_source_address_prefixes : trimspace(p)
    if trimspace(p) != "" && lower(trimspace(p)) != "*"
  ])
  traffic_test_ssh_allow_internet = length(local.traffic_test_ssh_source_cidrs) == 0
}

check "traffic_test_vms_need_sample_network" {
  assert {
    condition     = !var.create_traffic_test_vms || var.create_minimal_sample_network
    error_message = "create_traffic_test_vms requires create_minimal_sample_network = true (VMs are placed on the sample subnet)."
  }
}

resource "azurerm_network_security_rule" "traffic_test_ssh" {
  count                       = local.traffic_test_vms_enabled ? 1 : 0
  name                        = "${local.name_prefix}-allow-ssh-traffic-test"
  priority                    = 1100
  direction                   = "Inbound"
  access                      = "Allow"
  protocol                    = "Tcp"
  source_port_range           = "*"
  destination_port_range      = "22"
  source_address_prefix       = local.traffic_test_ssh_allow_internet ? "Internet" : null
  source_address_prefixes     = local.traffic_test_ssh_allow_internet ? null : local.traffic_test_ssh_source_cidrs
  destination_address_prefix  = "*"
  resource_group_name         = azurerm_resource_group.soc.name
  network_security_group_name = azurerm_network_security_group.sample[0].name
}

resource "azurerm_public_ip" "traffic_test" {
  count               = local.traffic_test_vms_enabled ? 2 : 0
  name                = "${local.name_prefix}-traffic-${count.index == 0 ? "a" : "b"}-pip"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = merge(local.common_tags, { role = "traffic-test" })
}

resource "azurerm_network_interface" "traffic_test" {
  count               = local.traffic_test_vms_enabled ? 2 : 0
  name                = "${local.name_prefix}-traffic-${count.index == 0 ? "a" : "b"}-nic"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  tags                = merge(local.common_tags, { role = "traffic-test" })

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.sample[0].id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.traffic_test[count.index].id
  }
}

resource "azurerm_linux_virtual_machine" "traffic_test_a" {
  count               = local.traffic_test_vms_enabled ? 1 : 0
  name                = "${local.name_prefix}-traffic-a"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  size                = var.traffic_test_vm_size
  tags                = merge(local.common_tags, { role = "traffic-test" })

  admin_username = var.traffic_test_vm_admin_username
  admin_ssh_key {
    username   = var.traffic_test_vm_admin_username
    public_key = var.traffic_test_vm_ssh_public_key
  }

  disable_password_authentication = true

  network_interface_ids = [
    azurerm_network_interface.traffic_test[0].id,
  ]

  os_disk {
    name                 = "${local.name_prefix}-traffic-a-os"
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }

  custom_data = base64encode(
    local.attack_lab_attacker_enabled ? templatefile("${path.module}/templates/attack_lab_attacker_cloud_init.yaml.tftpl", {
      peer_ip         = azurerm_network_interface.traffic_test[1].private_ip_address
      install_nmap    = local.port_scan_lab_enabled
      install_sshpass = local.ssh_brute_force_lab_enabled
    }) : templatefile("${path.module}/templates/ping_peer_cloud_init.yaml.tftpl", {
      peer_ip = azurerm_network_interface.traffic_test[1].private_ip_address
    })
  )

  lifecycle {
    precondition {
      condition     = trimspace(var.traffic_test_vm_ssh_public_key) != ""
      error_message = "traffic_test_vm_ssh_public_key must be set when create_traffic_test_vms is true."
    }
  }

  depends_on = [
    azurerm_subnet_network_security_group_association.sample,
  ]
}

resource "azurerm_linux_virtual_machine" "traffic_test_b" {
  count               = local.traffic_test_vms_enabled ? 1 : 0
  name                = "${local.name_prefix}-traffic-b"
  location            = azurerm_resource_group.soc.location
  resource_group_name = azurerm_resource_group.soc.name
  size                = var.traffic_test_vm_size
  tags                = merge(local.common_tags, { role = "traffic-test" })

  admin_username = var.traffic_test_vm_admin_username
  admin_ssh_key {
    username   = var.traffic_test_vm_admin_username
    public_key = var.traffic_test_vm_ssh_public_key
  }

  disable_password_authentication = true

  network_interface_ids = [
    azurerm_network_interface.traffic_test[1].id,
  ]

  os_disk {
    name                 = "${local.name_prefix}-traffic-b-os"
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts-gen2"
    version   = "latest"
  }

  custom_data = base64encode(
    local.ssh_brute_force_lab_enabled ? templatefile("${path.module}/templates/ssh_lab_target_cloud_init.yaml.tftpl", {
      peer_ip        = azurerm_network_interface.traffic_test[0].private_ip_address
      lab_username   = var.ssh_brute_force_lab_username
      lab_password   = local.ssh_brute_force_lab_password_effective
    }) : templatefile("${path.module}/templates/ping_peer_cloud_init.yaml.tftpl", {
      peer_ip = azurerm_network_interface.traffic_test[0].private_ip_address
    })
  )

  lifecycle {
    precondition {
      condition     = trimspace(var.traffic_test_vm_ssh_public_key) != ""
      error_message = "traffic_test_vm_ssh_public_key must be set when create_traffic_test_vms is true."
    }
  }

  depends_on = [
    azurerm_subnet_network_security_group_association.sample,
  ]
}
