# Identify bootc-based images via the standard VARIANT/VARIANT_ID
# os-release(5) fields (VARIANT_ID is already declared as unquoted by
# the base recipe, but neither field is written unless listed here).
OS_RELEASE_FIELDS += "VARIANT VARIANT_ID"

VARIANT = "bootc"
VARIANT_ID = "bootc"
