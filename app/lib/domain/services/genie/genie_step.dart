/// One thing the agent did while answering: a tool it called, with the
/// payload it passed and what came back. Shown live in the chat and kept with
/// the answer, so she can see how a reply came about.
enum GenieStepStatus { running, done, failed }

class GenieStep {
  final String id;
  final String name;
  final Map<String, dynamic> arguments;
  final GenieStepStatus status;

  /// What the tool returned (trimmed); null while it is still running.
  final String? result;

  const GenieStep({
    required this.id,
    required this.name,
    required this.arguments,
    required this.status,
    this.result,
  });

  GenieStep finished({required bool failed, required String result}) => GenieStep(
        id: id,
        name: name,
        arguments: arguments,
        status: failed ? GenieStepStatus.failed : GenieStepStatus.done,
        result: result,
      );
}
