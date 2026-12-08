#ifndef XNULOADER_PASSCODE_RNG_H
#define XNULOADER_PASSCODE_RNG_H

#include "efi.h"

typedef struct efi_rng_protocol efi_rng_protocol;

struct efi_rng_protocol {
	efi_status (EFIAPI *get_info)(efi_rng_protocol *self, uint64_t *algorithm_list_size, efi_guid *algorithm_list);
	efi_status (EFIAPI *get_rng)(efi_rng_protocol *self, efi_guid *algorithm, uint64_t length, uint8_t *value);
};

static inline void
passcode_rng_wipe(void *buffer, uint64_t size)
{
	volatile uint8_t *p = buffer;
	while (size != 0) {
		*p++ = 0;
		size--;
	}
}

static inline efi_status
passcode_rng_seed(efi_boot_services *services, uint8_t *seed, uint64_t size)
{
	static const efi_guid rng_protocol_guid = {
		0x3152bca5, 0xeade, 0x433d, { 0x86, 0x2e, 0xc0, 0x1c, 0xdc, 0x29, 0x1f, 0x44 }
	};
	efi_rng_protocol *rng = NULL;
	efi_status status;

	if (seed == NULL || size == 0) {
		return EFI_INVALID_PARAMETER;
	}
	if (services == NULL || services->locate_protocol == NULL) {
		status = EFI_UNSUPPORTED;
		goto failed;
	}
	status = services->locate_protocol(&rng_protocol_guid, NULL, (void **)&rng);
	if (EFI_ERROR(status)) {
		goto failed;
	}
	if (rng == NULL || rng->get_rng == NULL) {
		status = EFI_UNSUPPORTED;
		goto failed;
	}
	/* A NULL algorithm asks firmware for its default RNG algorithm. */
	status = rng->get_rng(rng, NULL, size, seed);
	if (EFI_ERROR(status)) {
		goto failed;
	}
	return status;

failed:
	passcode_rng_wipe(seed, size);
	return status;
}

#endif
