// SPDX-License-Identifier: GPL-2.0-only
/*
 * TEST ONLY: minimal CXL Type 2 driver for QEMU's cxl-type2 device
 * (1b36:0017, from the "hw/cxl: Add a CXL Type-2 device" RFC). It follows
 * tools/testing/cxl/test/accel.c, with the component register setup that a
 * real PCI device needs (as in drivers/net/ethernet/sfc/efx_cxl.c). Like sfc
 * it has no PCI reset handlers.
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/sizes.h>
#include <cxl/cxl.h>
#include <cxl/pci.h>

/*
 * TEST ONLY: classdev=1 adds the memdev without @attach, so the region that
 * auto-assembles from firmware decoders is not CXL_REGION_F_LOCK and
 * userspace can commit and reset it. The API is private to drivers/cxl.
 */
static bool classdev;
module_param(classdev, bool, 0444);
struct cxl_memdev *devm_cxl_add_classdev(struct cxl_dev_state *cxlds);

struct cxl_type2_test {
	struct cxl_dev_state cxlds;
	struct cxl_memdev *cxlmd;
	struct range range;
};

static u64 cxl_type2_test_capacity(struct pci_dev *pdev, u16 dvsec)
{
	u32 hi, lo;

	pci_read_config_dword(pdev, dvsec + PCI_DVSEC_CXL_RANGE_SIZE_HIGH(0), &hi);
	pci_read_config_dword(pdev, dvsec + PCI_DVSEC_CXL_RANGE_SIZE_LOW(0), &lo);

	/* Range Size Low holds size bits 31:28 in its top nibble. */
	return ((u64)hi << 32) | (lo & GENMASK(31, 28));
}

static int cxl_type2_test_probe(struct pci_dev *pdev,
				const struct pci_device_id *id)
{
	struct cxl_type2_test *t2;
	u64 capacity;
	u16 dvsec;
	int rc;

	rc = pcim_enable_device(pdev);
	if (rc)
		return rc;

	dvsec = pci_find_dvsec_capability(pdev, PCI_VENDOR_ID_CXL,
					  PCI_DVSEC_CXL_DEVICE);
	if (!dvsec)
		return -ENODEV;

	t2 = devm_cxl_dev_state_create(&pdev->dev, CXL_DEVTYPE_DEVMEM,
				       pci_get_dsn(pdev), dvsec,
				       struct cxl_type2_test, cxlds, false);
	if (!t2)
		return -ENOMEM;

	rc = cxl_pci_setup_regs(pdev, CXL_REGLOC_RBI_COMPONENT,
				&t2->cxlds.reg_map);
	if (rc)
		return rc;
	if (!t2->cxlds.reg_map.component_map.hdm_decoder.valid)
		return -ENODEV;

	t2->cxlds.media_ready = true;
	capacity = cxl_type2_test_capacity(pdev, dvsec);
	rc = cxl_set_capacity(&t2->cxlds, capacity);
	if (rc)
		return rc;

	if (classdev) {
		t2->cxlmd = devm_cxl_add_classdev(&t2->cxlds);
		if (IS_ERR(t2->cxlmd))
			return PTR_ERR(t2->cxlmd);
		pci_set_drvdata(pdev, t2);
		pci_info(pdev, "TYPE2 TEST: classdev %s, capacity %#llx\n",
			 "added", capacity);
		return 0;
	}

	t2->cxlmd = devm_cxl_probe_mem(&t2->cxlds, &t2->range);
	if (IS_ERR(t2->cxlmd))
		return PTR_ERR(t2->cxlmd);

	pci_set_drvdata(pdev, t2);
	pci_info(pdev, "TYPE2 TEST: attached region %pra, capacity %#llx\n",
		 &t2->range, capacity);
	return 0;
}

static const struct pci_device_id cxl_type2_test_ids[] = {
	{ PCI_DEVICE(PCI_VENDOR_ID_REDHAT, 0x0017) },
	{ }
};
MODULE_DEVICE_TABLE(pci, cxl_type2_test_ids);

static struct pci_driver cxl_type2_test_driver = {
	.name = KBUILD_MODNAME,
	.id_table = cxl_type2_test_ids,
	.probe = cxl_type2_test_probe,
};
module_pci_driver(cxl_type2_test_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("TEST ONLY: CXL Type 2 driver for QEMU cxl-type2");
MODULE_IMPORT_NS("CXL");
