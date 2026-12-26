import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:lichess_mobile/src/db/secure_storage.dart';
import 'package:lichess_mobile/src/model/offline_computer/explain_position.dart';
import 'package:lichess_mobile/src/model/offline_computer/openai_coach.dart';
import 'package:material_ui/material_ui.dart';

class ExplainSheet extends StatefulWidget {
  const ExplainSheet({required this.choices, super.key});

  final IList<ExplainPosition> choices;

  @override
  State<ExplainSheet> createState() => _ExplainSheetState();
}

class _ExplainSheetState extends State<ExplainSheet> {
  static const _storageKey = 'practice.openai.key.v1';
  final _keyField = TextEditingController();
  final _question = TextEditingController();
  final _scroll = ScrollController();
  late ExplainPosition _selected = widget.choices.first;
  OpenAiCoach? _request;
  String? _answer;
  String? _error;
  String? _savedKey;
  bool _saveKey = false;
  bool _loadingKey = true;

  @override
  void initState() {
    super.initState();
    _loadKey();
  }

  Future<void> _loadKey() async {
    try {
      final key = await SecureStorage.instance.read(key: _storageKey);
      if (mounted) setState(() => _savedKey = key);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not read your saved key. Enter a key to continue.');
    } finally {
      if (mounted) setState(() => _loadingKey = false);
    }
  }

  Future<void> _forget() async {
    setState(() => _loadingKey = true);
    try {
      await SecureStorage.instance.delete(key: _storageKey);
      if (!mounted) return;
      setState(() {
        _savedKey = null;
        _saveKey = false;
        _keyField.clear();
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not remove the saved key. Please try again.');
    } finally {
      if (mounted) setState(() => _loadingKey = false);
    }
  }

  Future<void> _send() async {
    if (_request != null || _loadingKey) return;
    final key = _savedKey ?? _keyField.text.trim();
    final question = _question.text.trim();
    if (_answer != null && question.isEmpty) {
      setState(() => _error = 'Type a follow-up question first.');
      return;
    }
    FocusScope.of(context).unfocus();
    final request = OpenAiCoach();
    setState(() {
      _request = request;
      _error = null;
    });
    try {
      final answer = await request.explain(
        apiKey: key,
        contextJson: _selected.contextJson,
        question: question,
        previousAnswer: _answer,
      );
      if (!mounted) return;
      setState(() {
        _answer = answer;
        _question.clear();
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
      if (_savedKey == null && _saveKey) {
        try {
          await SecureStorage.instance.write(key: _storageKey, value: key);
          if (mounted) {
            setState(() {
              _savedKey = key;
              _keyField.clear();
            });
          }
        } catch (_) {
          if (mounted) setState(() => _error = 'Your key could not be saved on this device.');
        }
      }
    } on CoachError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load the explanation. Try again.');
    } finally {
      request.close();
      if (mounted) setState(() => _request = null);
    }
  }

  @override
  void dispose() {
    _request?.close();
    _keyField.dispose();
    _question.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final busy = _request != null || _loadingKey;
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('Explain a move', style: theme.textTheme.titleLarge)),
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final choice in widget.choices)
                      ChoiceChip(
                        label: Text(choice.label),
                        selected: _selected == choice,
                        onSelected: busy
                            ? null
                            : (selected) {
                                if (!selected) return;
                                setState(() {
                                  _selected = choice;
                                  _error = null;
                                  _answer = null;
                                  _question.clear();
                                });
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_selected.line case final line?) ...[
                  Text('Engine line', style: theme.textTheme.labelLarge),
                  SelectableText(line),
                ] else
                  const Text(
                    'No engine continuation available for this move. The explanation may be limited.',
                  ),
                if (_answer case final answer?) ...[
                  const Divider(height: 24),
                  Text('OpenAI · ${OpenAiCoach.model}', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 6),
                  SelectableText(answer, style: theme.textTheme.bodyLarge),
                ],
                const SizedBox(height: 16),
                if (_loadingKey)
                  const LinearProgressIndicator()
                else if (_savedKey == null) ...[
                  TextField(
                    controller: _keyField,
                    enabled: !busy,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    autofillHints: null,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'Your OpenAI API key',
                      hintText: 'sk-…',
                    ),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Remember key in device secure storage'),
                    value: _saveKey,
                    onChanged: busy ? null : (v) => setState(() => _saveKey = v ?? false),
                  ),
                ] else
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: busy ? null : _forget,
                      icon: const Icon(Icons.key),
                      label: const Text('Remove saved API key'),
                    ),
                  ),
                TextField(
                  controller: _question,
                  enabled: !busy,
                  minLines: 1,
                  maxLines: 3,
                  maxLength: 350,
                  decoration: InputDecoration(
                    labelText: _answer == null ? 'Question (optional)' : 'Follow-up question',
                    hintText: 'Which threat did I miss?',
                    border: const OutlineInputBorder(),
                  ),
                ),
                Text(
                  'Sends positions, moves, engine analysis, your question and any prior answer to OpenAI. API charges apply. AI can be wrong.',
                  style: theme.textTheme.bodySmall,
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: 10),
                  Text(error, style: TextStyle(color: theme.colorScheme.error)),
                ],
                const SizedBox(height: 12),
                if (_request != null) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  const Text('Asking OpenAI…', textAlign: TextAlign.center),
                ] else
                  FilledButton.icon(
                    onPressed: busy ? null : _send,
                    icon: const Icon(Icons.chat_bubble_outline),
                    label: Text(_answer == null ? 'Explain with OpenAI' : 'Ask follow-up'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
