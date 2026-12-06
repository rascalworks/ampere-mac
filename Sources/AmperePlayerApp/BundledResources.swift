import Foundation

/// Resource bundle for files under `Resources/`.
///
/// Swift Package Manager generates `Bundle.module` and nests the files in a
/// resource bundle. The Xcode app target copies the same files into the app
/// bundle, which is `Bundle.main`.
enum BundledResources {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        Bundle.module
        #else
        Bundle.main
        #endif
    }
}
