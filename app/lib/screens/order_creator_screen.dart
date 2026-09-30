import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../backend/backend.dart';
import '../config/app_config.dart';
import '../constants/app_constants.dart';
import '../domain/domain.dart';
import '../presentation/presentation.dart';
import '../presentation/widgets/confirmation_dialog.dart';
import 'customer_form_screen.dart';
import '../presentation/widgets/wallet/wallet_balance_chip.dart';

/// AI-driven order creator. Tailor picks a customer, voice-dumps everything
/// about a multi-item visit, the agent proposes structured orders +
/// (optionally) a measurement record, and the tailor reviews / refines
/// before a single batched commit.
class OrderCreatorScreen extends StatefulWidget {
  /// Optional customer to start with — entry points that already know who
  /// the order is for (e.g. "create order for this customer" from a customer
  /// detail screen) pass this to skip the picker step.
  final Customer? initialCustomer;

  /// Auto-start the voice dump once a customer is selected. Used by the
  /// home-screen widget deep link. We wait for a customer (can't record an
  /// order with no one to attach it to) then pop the mic automatically.
  final bool autoStartVoice;

  const OrderCreatorScreen({
    super.key,
    this.initialCustomer,
    this.autoStartVoice = false,
  });

  @override
  State<OrderCreatorScreen> createState() => _OrderCreatorScreenState();
}

class _OrderCreatorScreenState extends State<OrderCreatorScreen> {
  late final OrderCreatorController _controller;
  // Owns the refinement-bar's text input. AiInputArea expects the parent to
  // own the controller so the parent can clear it on send and keep it in
  // sync with any voice-input append.
  final TextEditingController _feedbackCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _controller = OrderCreatorController(
      orderState: context.read<OrderState>(),
      orderRepository: context.read<OrderRepository>(),
      measurementState: context.read<MeasurementState>(),
      measurementRepository: context.read<MeasurementRepository>(),
    );
    if (widget.initialCustomer != null) {
      _controller.selectCustomer(widget.initialCustomer!);
    }
    _controller.addListener(_onPhaseChanged);
    // If we already have a customer (deep link with one, or detail-screen
    // entry), kick off the mic after first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoStartVoice());
  }

  bool _autoVoiceFired = false;

  void _maybeAutoStartVoice() {
    if (!widget.autoStartVoice || _autoVoiceFired) return;
    if (_controller.phase != CreatorPhase.ready) return;
    _autoVoiceFired = true;
    _recordInitialDump();
  }

  @override
  void dispose() {
    _controller.removeListener(_onPhaseChanged);
    _controller.dispose();
    _feedbackCtrl.dispose();
    super.dispose();
  }

  /// Pops back to the previous screen on a successful commit so the tailor
  /// lands in the orders list with the new entries already visible.
  void _onPhaseChanged() {
    _maybeAutoStartVoice();
    if (_controller.phase == CreatorPhase.done && mounted) {
      final count = _controller.savedOrders?.length ?? 0;
      final customer = _controller.customer;
      // Capture before navigating — this context unmounts on replacement.
      final navigator = Navigator.of(context);
      final messenger = ScaffoldMessenger.of(context);

      // Land on the customer's orders list (replacing the creator) so the
      // tailor immediately sees what was just created, instead of bouncing
      // back to wherever they started. Falls back to a plain pop if somehow
      // there's no customer.
      if (customer != null) {
        navigator.pushReplacementNamed(
          AppConstants.ordersListRoute,
          arguments: customer,
        );
      } else {
        navigator.pop();
      }

      messenger.showSnackBar(SnackBar(
        content: Text(
          count == 1 ? 'Created 1 order' : 'Created $count orders',
        ),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        return PopScope(
          canPop: !_controller.hasUnsavedWork && !_controller.isAgentBusy,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            final confirm = await ConfirmationDialog.show(
              context: context,
              title: 'Discard draft?',
              content:
                  'Your draft will be lost. Are you sure you want to leave?',
            );
            if (!context.mounted) return;
            if (confirm) Navigator.of(context).pop();
          },
          child: Scaffold(
            appBar: CustomAppBar(
              title: const Text('Create orders'),
              actions: [
                const Center(child: WalletBalanceChip()),
                TextButton(
                  onPressed: _controller.isAgentBusy
                      ? null
                      : _openManualForm,
                  child: const Text('Manual'),
                ),
              ],
            ),
            body: _buildBody(),
            bottomNavigationBar: _buildBottomBar(),
          ),
        );
      },
    );
  }

  // ── body ──────────────────────────────────────────────────────────────────

  Widget _buildBody() {
    return SafeArea(
      child: Padding(
        // Less padding at the bottom: the refine bar sits here and the
        // "Create N orders" bar follows right below, so a full spacing16 gap
        // between them reads as dead space.
        padding: const EdgeInsets.fromLTRB(
          AppConfig.spacing16,
          AppConfig.spacing16,
          AppConfig.spacing16,
          AppConfig.spacing8,
        ),
        child: _controller.phase == CreatorPhase.pickingCustomer
            ? _buildCustomerPicker()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _SelectedCustomerHeader(
                    customer: _controller.customer,
                    onChange: _controller.isAgentBusy ? null : _changeCustomer,
                  ),
                  const SizedBox(height: AppConfig.spacing16),
                  Expanded(child: _buildPhaseBody()),
                ],
              ),
      ),
    );
  }

  Widget _buildCustomerPicker() {
    return Consumer<CustomerState>(
      builder: (context, customerState, _) {
        return CustomerPicker(
          customers: customerState.customers,
          enabled: !_controller.isAgentBusy,
          onSelected: _onCustomerChosen,
          onCreateNew: _createCustomer,
        );
      },
    );
  }

  void _onCustomerChosen(Customer chosen) {
    _controller.selectCustomer(chosen);
  }

  Future<void> _createCustomer(String? prefillName) async {
    final created = await Navigator.of(context).push<Customer>(
      MaterialPageRoute(
        builder: (_) => CustomerFormScreen(
          initialName: prefillName,
          returnCustomerOnCreate: true,
        ),
      ),
    );
    if (!mounted || created == null) return;
    _controller.selectCustomer(created);
  }

  Future<void> _changeCustomer() async {
    if (_controller.hasUnsavedWork) {
      final confirm = await ConfirmationDialog.show(
        context: context,
        title: 'Change customer?',
        content: 'This will clear the current draft. Are you sure?',
      );
      if (!confirm) return;
    }
    _controller.changeCustomer();
  }

  Widget _buildPhaseBody() {
    switch (_controller.phase) {
      case CreatorPhase.pickingCustomer:
        // Handled by _buildCustomerPicker in _buildBody.
        return const SizedBox.shrink();
      case CreatorPhase.ready:
        return _buildReady();
      case CreatorPhase.transcribing:
      case CreatorPhase.agentRunning:
        return _buildAgentBusy();
      case CreatorPhase.reviewing:
        return _buildReview();
      case CreatorPhase.committing:
        return _buildHint(
          icon: Icons.save_outlined,
          text: 'Saving orders…',
          showSpinner: true,
        );
      case CreatorPhase.done:
        return const SizedBox.shrink();
      case CreatorPhase.error:
        return _buildError();
    }
  }

  Widget _buildReady() {
    final theme = Theme.of(context);
    // LayoutBuilder + minHeight=viewport keeps the hero block vertically
    // centered when there's room (the common case), but lets it scroll when
    // the keyboard slides up and shrinks the available space — otherwise the
    // fixed-height Column overflows the parent Expanded and Flutter paints
    // the yellow/black hazard stripes we were seeing.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: IntrinsicHeight(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.mic_none,
                    size: 64, color: theme.colorScheme.primary),
                const SizedBox(height: AppConfig.spacing16),
                Text(
                  'Record everything about this customer\'s visit',
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppConfig.spacing8),
                Text(
                  'Items to be stitched, prices, due dates, measurements — '
                  'speak naturally. The AI will split it into orders.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppConfig.spacing24),
                FilledButton.icon(
                  icon: const Icon(Icons.mic),
                  label: const Text('Start recording'),
                  onPressed: _recordInitialDump,
                ),
                const SizedBox(height: AppConfig.spacing12),
                TextButton.icon(
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Or build the draft manually'),
                  onPressed: _controller.addBlankOrder,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAgentBusy() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const LinearProgressIndicator(),
        const SizedBox(height: AppConfig.spacing16),
        Expanded(
          child: SingleChildScrollView(
            child: AgentLogView(
              entries: _controller.log,
              initiallyExpanded: true,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildReview() {
    final draft = _controller.draft;
    final theme = Theme.of(context);
    return Column(
      children: [
        // ── Scrollable content ──
        // Everything that isn't the refine bar lives here. Pulling the refine
        // bar out of the scroll view means the tailor doesn't have to scroll
        // past the orders / measurements / activity log every time she wants
        // to type a correction.
        Expanded(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_controller.agentCommentary != null) ...[
                  _CommentaryBanner(text: _controller.agentCommentary!),
                  const SizedBox(height: AppConfig.spacing12),
                ],
                _SectionHeader(label: 'Orders (${draft.orders.length})'),
                const SizedBox(height: AppConfig.spacing8),
                for (final order in draft.orders) ...[
                  ProposedOrderCard(
                    key: ValueKey(order.id),
                    order: order,
                    enabled: !_controller.isAgentBusy,
                    onEdit: ({
                      title,
                      value,
                      clearValue = false,
                      dueDate,
                      description,
                      clearDescription = false,
                      imagePaths,
                    }) =>
                        _controller.editOrder(
                      order.id,
                      title: title,
                      value: value,
                      clearValue: clearValue,
                      dueDate: dueDate,
                      description: description,
                      clearDescription: clearDescription,
                      imagePaths: imagePaths,
                    ),
                    onRemove: () => _controller.removeOrder(order.id),
                  ),
                  const SizedBox(height: AppConfig.spacing8),
                ],
                OutlinedButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Add order'),
                  onPressed: _controller.isAgentBusy
                      ? null
                      : _controller.addBlankOrder,
                ),
                const SizedBox(height: AppConfig.spacing16),
                if (draft.measurements.isNotEmpty) ...[
                  const _SectionHeader(label: 'Measurements'),
                  const SizedBox(height: AppConfig.spacing8),
                  for (final m in draft.measurements) ...[
                    ProposedMeasurementCard(
                      key: ValueKey(m.id),
                      measurement: m,
                      enabled: !_controller.isAgentBusy,
                      onEdit: (v) =>
                          _controller.editMeasurement(m.id, description: v),
                      onRemove: () => _controller.removeMeasurement(m.id),
                    ),
                    const SizedBox(height: AppConfig.spacing8),
                  ],
                ] else ...[
                  TextButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add measurement'),
                    onPressed: _controller.isAgentBusy
                        ? null
                        : _controller.addBlankMeasurement,
                  ),
                ],
                const SizedBox(height: AppConfig.spacing16),
                if (_controller.transcript != null) ...[
                  _TranscriptPreview(text: _controller.transcript!),
                  const SizedBox(height: AppConfig.spacing12),
                ],
                AgentLogView(entries: _controller.log),
                const SizedBox(height: AppConfig.spacing16),
              ],
            ),
          ),
        ),

        // ── Pinned refine bar ──
        // Sits between the scrolling content above and the "Create N orders"
        // CTA in the bottom-nav slot. Subtle top divider separates it from
        // the scroll area so the boundary is visible when the content above
        // is mid-scroll.
        Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
          ),
          padding: const EdgeInsets.only(top: AppConfig.spacing12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppConfig.spacing4,
                ),
                child: Text(
                  'Refine',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: AppConfig.spacing4),
              // Same visuals as the AI chat input. The mic opens a
              // bottom-sheet recorder rather than swapping the bar into
              // voice mode inline — the order creator already has the
              // "Create N orders" sticky CTA below; the inline voice UI's
              // Done/Send buttons would land behind it.
              AiInputBar(
                controller: _feedbackCtrl,
                isLoading: _controller.isAgentBusy,
                inline: true,
                hintText: 'Refine the draft…',
                onSend: _submitFeedback,
                onMicTap: _recordFeedbackViaSheet,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildError() {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppConfig.spacing16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error_outline,
                size: 64, color: theme.colorScheme.error),
            const SizedBox(height: AppConfig.spacing12),
            Text(
              _controller.errorMessage ?? 'Something went wrong.',
              style: theme.textTheme.bodyMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppConfig.spacing24),
            FilledButton.icon(
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
              onPressed: () {
                _controller.clearError();
                if (_controller.transcript == null) {
                  _recordInitialDump();
                }
              },
            ),
            const SizedBox(height: AppConfig.spacing8),
            TextButton.icon(
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Continue in manual form'),
              onPressed: _openManualForm,
            ),
          ],
        ),
      ),
    );
  }

  

  Widget _buildHint({
    required IconData icon,
    required String text,
    bool showSpinner = false,
  }) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 48, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: AppConfig.spacing12),
          Text(
            text,
            style: theme.textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
          if (showSpinner) ...[
            const SizedBox(height: AppConfig.spacing16),
            const CircularProgressIndicator(),
          ],
        ],
      ),
    );
  }

  // ── bottom bar (commit button) ────────────────────────────────────────────

  Widget? _buildBottomBar() {
    if (_controller.phase != CreatorPhase.reviewing) return null;
    final theme = Theme.of(context);
    final count = _controller.draft.orders.length;
    final missingDue = _controller.ordersMissingDueDate;
    return SafeArea(
      child: Padding(
        // No top padding — the refine bar above already provides separation;
        // an extra top inset here just widens the gap to the red hint.
        padding: const EdgeInsets.fromLTRB(
          AppConfig.spacing12,
          0,
          AppConfig.spacing12,
          AppConfig.spacing12,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Why is the button disabled? Tell the tailor she still needs a
            // due date — orders never auto-fill one.
            if (missingDue > 0) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.event_busy,
                      size: 16, color: theme.colorScheme.error),
                  const SizedBox(width: AppConfig.spacing8),
                  Flexible(
                    child: Text(
                      missingDue == 1
                          ? 'Set a due date on 1 order to create'
                          : 'Set a due date on $missingDue orders to create',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.error),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppConfig.spacing8),
            ],
            FilledButton.icon(
              icon: const Icon(Icons.check),
              label: Text(
                  count == 1 ? 'Create 1 order' : 'Create $count orders'),
              onPressed: _controller.canCommit ? _commit : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── actions ───────────────────────────────────────────────────────────────

  Future<void> _recordInitialDump() async {
    final result = await StreamingVoiceBottomSheet.show(context);
    if (!mounted) return;
    if (result == null || result.text.trim().isEmpty) return;
    await _controller.submitVoiceDump(
      transcript: result.text,
      audioPath: result.audioWavPath,
    );
  }


  /// Triggered when the refinement bar's mic button is tapped. Pops the
  /// shared voice bottom sheet (same one the initial dump uses), then
  /// resolves the result with the smart-Done-on-empty rule:
  ///   - empty text field → send transcript straight to the agent
  ///   - non-empty text field → append, let the tailor review and tap Send
  Future<void> _recordFeedbackViaSheet() async {
    final result = await StreamingVoiceBottomSheet.show(context);
    if (!mounted) return;
    if (result == null) return;
    final captured = result.text.trim();
    if (captured.isEmpty) return;

    if (_feedbackCtrl.text.trim().isEmpty) {
      _controller.submitFeedback(captured);
    } else {
      _feedbackCtrl.text = '${_feedbackCtrl.text.trim()} $captured';
      _feedbackCtrl.selection =
          TextSelection.collapsed(offset: _feedbackCtrl.text.length);
    }
  }

  /// Send handler for the refinement bar's text mode (also triggered via the
  /// keyboard's Send action). Trims, clears the field, and forwards to the
  /// agent.
  void _submitFeedback(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _feedbackCtrl.clear();
    _controller.submitFeedback(trimmed);
  }

  Future<void> _commit() async {
    await _controller.commit();
  }

  void _openManualForm() {
    Navigator.of(context).pushReplacementNamed(
      AppConstants.orderFormRoute,
      arguments: {
        'customer': _controller.customer,
        if (_controller.transcript != null)
          'initialDescription': _controller.transcript,
      },
    );
  }
}

// ── helper widgets ──────────────────────────────────────────────────────────

class _SelectedCustomerHeader extends StatelessWidget {
  final Customer? customer;
  final VoidCallback? onChange;

  const _SelectedCustomerHeader({required this.customer, required this.onChange});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final name = customer?.name ?? 'Customer';

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConfig.cardBorderRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppConfig.spacing16,
          vertical: AppConfig.spacing8,
        ),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: colorScheme.secondaryContainer,
              foregroundColor: colorScheme.onSecondaryContainer,
              child: const Icon(Icons.person),
            ),
            const SizedBox(width: AppConfig.spacing12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Customer', style: theme.textTheme.labelMedium),
                  Text(
                    name,
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (onChange != null)
              TextButton.icon(
                onPressed: onChange,
                icon: const Icon(Icons.swap_horiz, size: 18),
                label: const Text('Change'),
              ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;
  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
    );
  }
}

class _CommentaryBanner extends StatelessWidget {
  final String text;
  const _CommentaryBanner({required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      color: cs.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(AppConfig.spacing12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.auto_awesome, color: cs.onPrimaryContainer),
            const SizedBox(width: AppConfig.spacing8),
            Expanded(
              child: Text(
                text,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: cs.onPrimaryContainer,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TranscriptPreview extends StatefulWidget {
  final String text;
  const _TranscriptPreview({required this.text});

  @override
  State<_TranscriptPreview> createState() => _TranscriptPreviewState();
}

class _TranscriptPreviewState extends State<_TranscriptPreview> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.all(AppConfig.spacing12),
              child: Row(
                children: [
                  Icon(Icons.subject, color: theme.colorScheme.primary),
                  const SizedBox(width: AppConfig.spacing8),
                  Expanded(
                    child: Text('Voice transcript',
                        style: theme.textTheme.titleSmall),
                  ),
                  Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                ],
              ),
            ),
          ),
          if (_expanded) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(AppConfig.spacing12),
              child: Text(
                widget.text,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
