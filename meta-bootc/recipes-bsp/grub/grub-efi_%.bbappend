# The bootc ESP stub locates the root partition with 'search --label',
# which needs the search_label module linked into the standalone image
# (there is no module directory on the ESP to load it from at runtime).
GRUB_BUILDIN:append = " search_label"
