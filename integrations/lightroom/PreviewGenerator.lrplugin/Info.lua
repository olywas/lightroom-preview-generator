local version = { major = 1, minor = 8, revision = 18, build = 0 }
local label = string.format(' (%d.%d.%d)', version.major, version.minor, version.revision)

return {
    LrSdkVersion = 15.0,
    LrSdkMinimumVersion = 15.0,
    LrToolkitIdentifier = 'com.previewgenerator.lightroom',
    LrPluginName = 'Preview Generator',
    LrPluginInfoProvider = 'PreviewGeneratorDiagnostics.lua',
    LrExportServiceProvider = {
        title = 'Preview Generator',
        file = 'PreviewGeneratorExport.lua',
    },
    VERSION = version,
    LrLibraryMenuItems = {
        { title = LOC '$$$/PreviewGenerator/Menu/Generate=Preview Generator – Generate previews', file = 'GeneratePreviews.lua' },
        { title = LOC '$$$/PreviewGenerator/Menu/Check=Preview Generator – Check for updates' .. label, file = 'CheckUpdates.lua' },
        { title = LOC '$$$/PreviewGenerator/Menu/Diagnostics=Preview Generator – Show diagnostics folder', file = 'OpenDiagnostics.lua' },
    },
}
