#ifndef ARC_CORE_ARC_BUNDLED_EXTENSIONS_H_
#define ARC_CORE_ARC_BUNDLED_EXTENSIONS_H_

class Profile;

namespace arc {

// Installs the extensions shipped in ArcCore.framework's
// Resources/bundled-extensions into `profile` once its extension system is
// ready, and updates them in place when the framework carries a newer version.
// An extension the user removed is never installed again. Safe to call more
// than once per profile.
void StartBundledExtensions(Profile* profile);

}  // namespace arc

#endif  // ARC_CORE_ARC_BUNDLED_EXTENSIONS_H_
