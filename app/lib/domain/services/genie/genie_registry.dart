import 'package:langchain/langchain.dart';

import 'genie_skill_selector.dart';
import 'genie_skills.dart';
import 'genie_tool.dart';
import 'tools/read_tools.dart';
import 'tools/stage_tools.dart';

/// Every tool the agent can ever call, by name. Which of them the model is
/// offered on a given call is decided by [GenieSkillSet].
class GenieToolRegistry {
  final Map<String, GenieTool> _tools;

  GenieToolRegistry(Iterable<GenieTool> tools)
      : _tools = {for (final t in tools) t.name: t};

  factory GenieToolRegistry.standard() => GenieToolRegistry([
        ...GenieReadTools.build(),
        ...GenieStageTools.build(),
        _loadSkillTool,
      ]);

  GenieTool? operator [](String name) => _tools[name];

  Iterable<String> get names => _tools.keys;

  /// Tool specs to send for [names]. A read-only device never gets a tool
  /// that would change shop data.
  List<ToolSpec> specsFor(Set<String> names, {required bool canWrite}) => [
        for (final t in _tools.values)
          if (names.contains(t.name) && (canWrite || !t.mutatesData)) t.spec,
      ];

  static final _loadSkillTool = GenieTool(
    kind: GenieToolKind.control,
    spec: ToolSpec(
      name: genieLoadSkillTool,
      description:
          'Load extra instructions and tools for a kind of task you were not '
          'given yet (see the skill list in the system prompt). Call it, then '
          'carry on with the user\'s request.',
      inputJsonSchema: {
        'type': 'object',
        'properties': {
          'skill': {
            'type': 'string',
            'enum': [for (final s in GenieSkills.all) s.id],
          },
        },
        'required': ['skill'],
      },
    ),
    run: (args, env) async {
      final id = (args['skill'] as String?)?.trim() ?? '';
      if (GenieSkills.byId(id) == null) {
        return GenieToolResult.error('Unknown skill "$id".');
      }
      return GenieToolResult('{"loaded": "$id"}', unlockSkill: id);
    },
  );
}
