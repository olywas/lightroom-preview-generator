local version = { major = 0, minor = 1, revision = 3, build = 0 }
local label = string.format(' (%d.%d.%d)', version.major, version.minor, version.revision)

return {
    LrSdkVersion = 15.0,
    LrSdkMinimumVersion = 15.0,
    LrToolkitIdentifier = 'com.previewgenerator.lightroom',
    LrPluginName = 'Preview Generator',
    LrExportServiceProvider = {
        title = 'Preview Generator',
        file = 'PreviewGeneratorExport.lua',
        builtInPresetsDir = 'ExportPresets',
    },
    VERSION = version,
    LrLibraryMenuItems = {
        { title = LOC '$$$/PreviewGenerator/Menu/Generate=Preview Generator – Generate previews', file = 'GeneratePreviews.lua' },
        { title = LOC '$$$/PreviewGenerator/Menu/Check=Preview Generator – Check for updates' .. label, file = 'CheckUpdates.lua' },
    },
}
