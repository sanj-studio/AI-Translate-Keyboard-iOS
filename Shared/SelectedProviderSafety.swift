import Foundation

public enum SelectedProviderSafety {
    public static func sendConfigurationChanged(from old: TranslationSettings, to current: TranslationSettings) -> Bool {
        old.source != current.source || old.target != current.target || old.tone != current.tone ||
        old.selectedProvider != current.selectedProvider || old.fastMode != current.fastMode ||
        old.providerConfigurations != current.providerConfigurations
    }
    /// Configuration snapshots fence both ends of an in-flight request. Changing
    /// receive language alone does not invalidate an unrelated send draft.
    public static func validate(_ request: TranslationRequest, current: TranslationSettings) throws {
        try request.validate()
        guard request.settings.selectedProvider == current.selectedProvider,
              request.settings.fastMode == current.fastMode,
              request.settings.providerConfiguration.modelID == current.providerConfiguration.modelID,
              request.settings.providerConfiguration.reasoningEfforts == current.providerConfiguration.reasoningEfforts else {
            throw CancellationError()
        }
    }
}
