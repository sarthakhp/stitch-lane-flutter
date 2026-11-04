import 'genie_skills.dart';
import 'tools/stage_tools.dart';

/// Which skills are loaded for the next model call.
///
/// Starts from the request text (keyword triggers, so the common case needs no
/// extra round trip) and grows when the model calls `load_skill`. Never
/// shrinks within a run.
class GenieSkillSet {
  final Set<String> _loaded = {};

  GenieSkillSet.forRequest(
    String text, {
    required bool canWrite,
    Set<String> extra = const {},
  }) {
    for (final skill in GenieSkills.all) {
      if (skill.writes && !canWrite) continue;
      if (skill.matches(text)) _loaded.add(skill.id);
    }
    // The change tools are always on a device that may change things: a model
    // that has to ask for them first tends to say "done" and stop instead.
    if (canWrite) _loaded.add('changes');
    if (_loaded.isEmpty) {
      for (final id in GenieSkills.defaultIds) {
        final skill = GenieSkills.byId(id);
        if (skill != null && (canWrite || !skill.writes)) _loaded.add(id);
      }
    }
    // Skills carried over from earlier in the chat are added on top, so the
    // set only ever grows within a chat.
    _loaded.addAll(extra);
    _canWrite = canWrite;
  }

  late final bool _canWrite;

  Set<String> get loadedIds => Set.unmodifiable(_loaded);

  List<GenieSkill> get loaded => [
        for (final s in GenieSkills.all)
          if (_loaded.contains(s.id)) s,
      ];

  /// Skills the model may still load (shown in the catalog).
  List<GenieSkill> get available => [
        for (final s in GenieSkills.all)
          if (!_loaded.contains(s.id) && (_canWrite || !s.writes)) s,
      ];

  /// Returns false for an unknown skill or one this device may not use.
  bool load(String id) {
    final skill = GenieSkills.byId(id);
    if (skill == null || (skill.writes && !_canWrite)) return false;
    _loaded.add(id);
    return true;
  }

  /// Names of every tool the model may call right now.
  Set<String> get toolNames => {
        ...genieCoreTools,
        for (final s in loaded) ...s.tools,
        genieLoadSkillTool,
      };
}

const genieLoadSkillTool = 'load_skill';

/// Names of the tools that only exist for writers; used to assert a reader
/// device never sees them.
const genieWriteToolNames = {
  GenieStageToolNames.createOrders,
  GenieStageToolNames.addMeasurement,
  GenieStageToolNames.addCustomer,
  GenieStageToolNames.addOrderNote,
  GenieStageToolNames.draftMessage,
};
