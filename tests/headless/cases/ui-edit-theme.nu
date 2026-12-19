use ../lib.nu *

# The theme editor's cards have border_above and no node extras, which crashed dui's painting.
start
cli theme new Crashy | ignore
steps home idle "click:@Themes" idle "rclick:@Crashy" idle "click:@Edit theme" idle "see:@Change background" | ignore
