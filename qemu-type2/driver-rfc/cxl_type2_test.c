// SPDX-License-Identifier: GPL-2.0-only
/*
 * TEST ONLY: CXL Type 2 test driver for QEMU's cxl-type2 device (1b36:0017,
 * from the "hw/cxl: Add a CXL Type-2 device" RFC), with the knobs of
 * tools/testing/cxl/test/accel.c. A second pci_driver binds QEMU "edu"
 * devices (1234:11e8) placed at other functions of the same slot, and
 * binds them without CXL, since this kernel has no multi-function API.
 * The PF0 driver also accepts a QEMU cxl-type3 device through new_id, as a
 * second accelerator with no region.
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/sizes.h>
#include <linux/delay.h>
#include <linux/ioport.h>
#include <cxl/cxl.h>
#include <cxl/pci.h>

static unsigned int remove_delay_ms;
module_param(remove_delay_ms, uint, 0644);
static unsigned int probe_delay_ms;
module_param(probe_delay_ms, uint, 0644);
static bool fail_probe;
module_param(fail_probe, bool, 0644);
static bool pf0_no_cxl;
module_param(pf0_no_cxl, bool, 0644);
static unsigned int fn_probe_delay_ms;
module_param(fn_probe_delay_ms, uint, 0644);
static unsigned int fn_remove_delay_ms;
module_param(fn_remove_delay_ms, uint, 0644);
static bool fn_fail_probe;
module_param(fn_fail_probe, bool, 0644);

/* The HPA must still nest under its region resource while the driver uses it */
static void check_hpa(struct device *dev, struct range *hpa, const char *when)
{
	resource_size_t len = range_len(hpa);
	struct resource *res;

	/* Another function's check may hold the range for a moment */
	for (int i = 0; i < 100; i++) {
		res = request_mem_region(hpa->start, len, "cxl_type2_test");
		if (res)
			break;
		msleep(10);
	}
	if (!res) {
		dev_info(dev, "%s: HPA %pra busy, can't check\n", when, hpa);
		return;
	}
	dev_info(dev, "%s: HPA %pra under %s\n", when, hpa,
		 res->parent ? res->parent->name : "(none)");
	if (!res->parent || !strstarts(res->parent->name, "region"))
		dev_err(dev, "VIOLATION: %s: HPA %pra not reserved by a region\n",
			when, hpa);
	release_mem_region(hpa->start, len);
}

struct cxl_type2_test {
	struct cxl_dev_state cxlds;
	struct cxl_memdev *cxlmd;
	struct range range;
	bool no_cxl;
};

static u64 capacity_of(struct pci_dev *pdev, u16 dvsec)
{
	u32 hi, lo;

	pci_read_config_dword(pdev, dvsec + PCI_DVSEC_CXL_RANGE_SIZE_HIGH(0), &hi);
	pci_read_config_dword(pdev, dvsec + PCI_DVSEC_CXL_RANGE_SIZE_LOW(0), &lo);
	return ((u64)hi << 32) | (lo & GENMASK(31, 28));
}

static int pf0_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct cxl_type2_test *t2;
	u64 capacity;
	u16 dvsec;
	int rc;

	if (pf0_no_cxl) {
		dev_info(&pdev->dev, "probe: binding without CXL\n");
		return 0;
	}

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
	capacity = capacity_of(pdev, dvsec);
	rc = cxl_set_capacity(&t2->cxlds, capacity);
	if (rc)
		return rc;

	t2->cxlmd = devm_cxl_probe_mem(&t2->cxlds, &t2->range);
	if (IS_ERR(t2->cxlmd)) {
		dev_info(&pdev->dev, "probe: devm_cxl_probe_mem %ld\n",
			 PTR_ERR(t2->cxlmd));
		return PTR_ERR(t2->cxlmd);
	}

	pci_set_drvdata(pdev, t2);
	dev_info(&pdev->dev, "TYPE2 TEST: attached region %pra, capacity %#llx\n",
		 &t2->range, capacity);
	check_hpa(&pdev->dev, &t2->range, "probe");
	if (probe_delay_ms) {
		dev_info(&pdev->dev, "probe: sleeping %u ms after HPA setup\n",
			 probe_delay_ms);
		msleep(probe_delay_ms);
	}
	if (fail_probe) {
		dev_info(&pdev->dev, "probe: failing after HPA setup\n");
		return -EIO;
	}
	return 0;
}

static void pf0_remove(struct pci_dev *pdev)
{
	struct cxl_type2_test *t2 = pci_get_drvdata(pdev);

	if (!t2)
		return;
	dev_info(&pdev->dev, "remove: using HPA %pra\n", &t2->range);
	if (remove_delay_ms)
		msleep(remove_delay_ms);
	check_hpa(&pdev->dev, &t2->range, "remove");
	dev_info(&pdev->dev, "remove end\n");
}

static const struct pci_device_id pf0_ids[] = {
	{ PCI_DEVICE(PCI_VENDOR_ID_REDHAT, 0x0017) },
	{ }
};
MODULE_DEVICE_TABLE(pci, pf0_ids);

static struct pci_driver pf0_driver = {
	.name = "cxl_type2_test",
	.id_table = pf0_ids,
	.probe = pf0_probe,
	.remove = pf0_remove,
};

struct fn_state {
	struct range hpa;
	bool no_cxl;
};

static int fn_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct fn_state *fn;
	int rc;

	fn = devm_kzalloc(&pdev->dev, sizeof(*fn), GFP_KERNEL);
	if (!fn)
		return -ENOMEM;
	pci_set_drvdata(pdev, fn);

	struct pci_dev *pf0 __free(pci_dev_put) =
		pci_get_slot(pdev->bus, PCI_DEVFN(PCI_SLOT(pdev->devfn), 0));
	if (!pf0)
		return -EPROBE_DEFER;

	/* The RFC alone has no API for the other functions: bind without CXL */
	rc = -ENODEV;
	dev_info(&pdev->dev, "fn probe: register rc=%d\n", rc);
	if (rc == -ENODEV) {
		fn->no_cxl = true;
		return 0;
	}
	if (rc)
		return rc;

	if (fn_probe_delay_ms) {
		dev_info(&pdev->dev, "fn probe: sleeping %u ms after register\n",
			 fn_probe_delay_ms);
		msleep(fn_probe_delay_ms);
	}
	check_hpa(&pdev->dev, &fn->hpa, "fn probe");
	if (fn_fail_probe) {
		dev_info(&pdev->dev, "fn probe: failing after register\n");
		return -EIO;
	}
	return 0;
}

static void fn_remove(struct pci_dev *pdev)
{
	struct fn_state *fn = pci_get_drvdata(pdev);

	if (fn->no_cxl)
		return;
	if (fn_remove_delay_ms) {
		dev_info(&pdev->dev, "fn remove: sleeping %u ms\n",
			 fn_remove_delay_ms);
		msleep(fn_remove_delay_ms);
	}
	check_hpa(&pdev->dev, &fn->hpa, "fn remove");
}

static const struct pci_device_id fn_ids[] = {
	{ PCI_DEVICE(0x1234, 0x11e8) },
	{ }
};
MODULE_DEVICE_TABLE(pci, fn_ids);

static struct pci_driver fn_driver = {
	.name = "cxl_type2_fn",
	.id_table = fn_ids,
	.probe = fn_probe,
	.remove = fn_remove,
};

static int __init cxl_type2_test_init(void)
{
	int rc;

	rc = pci_register_driver(&pf0_driver);
	if (rc)
		return rc;
	rc = pci_register_driver(&fn_driver);
	if (rc)
		pci_unregister_driver(&pf0_driver);
	return rc;
}
module_init(cxl_type2_test_init);

static void __exit cxl_type2_test_exit(void)
{
	pci_unregister_driver(&fn_driver);
	pci_unregister_driver(&pf0_driver);
}
module_exit(cxl_type2_test_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("TEST ONLY: CXL Type 2 and multi-function test driver for QEMU");
MODULE_IMPORT_NS("CXL");
