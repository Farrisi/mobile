import 'dart:async';

import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:lichess_mobile/src/db/secure_storage.dart';
import 'package:lichess_mobile/src/model/offline_computer/chatgpt_auth.dart';
import 'package:lichess_mobile/src/model/offline_computer/explain_position.dart';
import 'package:lichess_mobile/src/model/offline_computer/openai_coach.dart';
import 'package:lichess_mobile/src/utils/system.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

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

  static const _planStorageKey = 'practice.chatgpt.oauth.v1';
  static final _accounts = ChatGptAccounts(
    read: () => SecureStorage.instance.read(key: _planStorageKey),
    write: (data) => SecureStorage.instance.write(key: _planStorageKey, value: data),
  );
  bool _usePlan = true;
  bool _planReady = false;
  ChatGptLogin? _login;
  String? _loginStatus;
  bool _browserChecked = false;
  String? _answerModel;

  void _resetAnswer() {
    _answer = null;
    _answerModel = null;
    _error = null;
  }

  Future<bool> _openBrowser(Uri uri) async {
    if (await System.instance.openChatGptTab(uri)) return true;
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _connect([String? client]) => _runBrowser(client: client);

  Future<void> _runBrowser({String? client, bool checkOnly = false}) async {
    if (_login != null || _request != null || _loadingKey) return;
    FocusScope.of(context).unfocus();
    final login = ChatGptLogin(
      onProgress: (message) {
        if (mounted) setState(() => _loginStatus = message);
      },
    );
    setState(() {
      _login = login;
      _loginStatus = null;
      _browserChecked = false;
      _resetAnswer();
    });
    try {
      if (checkOnly) {
        await login.checkBrowser(_openBrowser);
        if (mounted && !login.cancelled) setState(() => _browserChecked = true);
        return;
      }
      if (!_planReady) {
        await _accounts.load();
        if (!mounted) return;
        _planReady = true;
      }
      await _accounts.connect(login, _openBrowser, id: client);
      if (!mounted || login.cancelled) return;
      if (_accounts.showWelcome) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Your ChatGPT plan is connected'),
            content: const Text(
              'Explanations use your ChatGPT allowance or eligible credits. Review usage or set a limit for this app in ChatGPT settings.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Got it')),
            ],
          ),
        );
        await _accounts.dismissWelcome();
      }
    } on CoachError catch (e) {
      if (mounted && !login.cancelled) setState(() => _error = e.message);
    } on TimeoutException {
      if (mounted && !login.cancelled) {
        setState(() => _error = 'OpenAI did not respond in time. Start a fresh sign-in.');
      }
    } catch (_) {
      if (mounted && !login.cancelled) {
        setState(
          () => _error = checkOnly
              ? 'Could not run the browser check. Check your default browser and try again.'
              : 'Could not complete sign-in. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _login = null);
    }
  }

  Future<void> _disconnect() async {
    setState(() {
      _loadingKey = true;
      _resetAnswer();
    });
    try {
      final revoked = await _accounts.signOut();
      if (mounted && !revoked)
        setState(
          () => _error = 'Signed out on this phone. Remote sign-out was not confirmed. Disconnect in ChatGPT settings.',
        );
    } catch (_) {
      if (mounted) setState(() => _error = 'Unable to remove the session. Please retry sign-out.');
    } finally {
      if (mounted) setState(() => _loadingKey = false);
    }
  }

  Future<void> _usage() async {
    try {
      if (await launchUrl(
        Uri.https('chatgpt.com', '/settings/usage'),
        mode: LaunchMode.externalApplication,
      ))
        return;
    } catch (_) {}
    if (mounted) setState(() => _error = 'Open ChatGPT settings and select Usage.');
  }

  @override
  void initState() {
    super.initState();
    _loadKey();
  }

  Future<void> _loadKey() async {
    try {
      await _accounts.load();
      if (!mounted) return;
      _planReady = true;
      final key = await SecureStorage.instance.read(key: _storageKey);
      if (mounted) setState(() => _savedKey = key);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not read secure storage. Try again or use an API key.');
      }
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
    if (_request != null || _loadingKey || _login != null) return;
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
      if (_usePlan) {
        final account = _accounts.active;
        if (account == null || !_accounts.enabled) {
          throw const CoachError('Connect your ChatGPT plan first.');
        }
        final token = await _accounts.accessToken(account);
        if (!mounted) return;
        final result = await request.explainWithPlan(
          token: token,
          contextJson: _selected.contextJson,
          question: question,
          previousAnswer: _answer,
        );
        if (!mounted) return;
        setState(() {
          _answer = result.answer;
          _answerModel = result.model;
          _question.clear();
        });
        if (_scroll.hasClients) _scroll.jumpTo(0);
        return;
      }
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
    _login?.cancel();
    _request?.close();
    _keyField.dispose();
    _question.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final busy = _request != null || _loadingKey || _login != null;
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
                  Text(
                    _usePlan
                        ? 'ChatGPT · ${_answerModel ?? 'Plan'}'
                        : 'OpenAI · ${OpenAiCoach.model}',
                    style: theme.textTheme.labelLarge,
                  ),
                  const SizedBox(height: 6),
                  SelectableText(answer, style: theme.textTheme.bodyLarge),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final plan in [true, false])
                      ChoiceChip(
                        label: Text(plan ? 'ChatGPT plan' : 'API key'),
                        selected: plan == _usePlan,
                        onSelected: busy
                            ? null
                            : (yes) {
                                if (!yes) return;
                                setState(() {
                                  _usePlan = plan;
                                  _resetAnswer();
                                  _keyField.clear();
                                });
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_loadingKey)
                  const LinearProgressIndicator()
                else if (_usePlan) ...[
                  if (_login != null) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 8),
                    Text(_loginStatus ?? 'Preparing browser…'),
                    TextButton(onPressed: _login!.cancel, child: const Text('Cancel')),
                  ] else ...[
                    if (_accounts.active case final id?) ...[
                      Text(
                        _accounts.enabled ? 'Using ChatGPT plan' : 'Plan access is off',
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(_accounts.label(id), overflow: TextOverflow.ellipsis),
                      if (!_accounts.enabled)
                        FilledButton(
                          onPressed: busy ? null : () => _connect(id),
                          child: const Text('Enable ChatGPT plan usage'),
                        ),
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(onPressed: _usage, child: const Text('Manage usage')),
                          if (_accounts.enabled)
                            TextButton(
                              onPressed: busy ? null : () => _connect(id),
                              child: const Text('Reconnect'),
                            ),
                          TextButton(
                            onPressed: busy ? null : _disconnect,
                            child: const Text('Sign out'),
                          ),
                        ],
                      ),
                    ] else ...[
                      const Text(
                        'Use your ChatGPT allowance or eligible credits for move explanations. Sign in and approve plan usage in the browser.',
                      ),
                      const SizedBox(height: 10),
                    ],
                    for (final client in _accounts.registrations.where(
                      (id) => id != _accounts.active,
                    ))
                      OutlinedButton(
                        onPressed: busy ? null : () => _connect(client),
                        child: Text(
                          'Continue as ${_accounts.label(client)}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (_accounts.registrations.isEmpty)
                      FilledButton(
                        onPressed: busy ? null : _connect,
                        child: const Text('Continue with ChatGPT'),
                      )
                    else
                      TextButton(
                        onPressed: busy ? null : _connect,
                        child: const Text('Add another ChatGPT account'),
                      ),
                    if (!_accounts.enabled) ...[
                      TextButton(
                        onPressed: busy ? null : () => _runBrowser(checkOnly: true),
                        child: const Text('Check browser connection'),
                      ),
                      if (_browserChecked)
                        const Text(
                          'Your browser reached the app. If Allow still spins, try another browser or switch networks before signing in again.',
                        ),
                    ],
                  ],
                  const SizedBox(height: 10),
                ] else if (_savedKey == null) ...[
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
                  'Sends the position, moves, analysis, question and any prior answer to OpenAI. '
                  "${_usePlan ? 'Uses your ChatGPT plan or eligible credits.' : 'API charges apply.'} AI can be wrong.",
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
                ] else if (!_usePlan || (_planReady && _accounts.enabled && _login == null))
                  FilledButton.icon(
                    onPressed: busy ? null : _send,
                    icon: const Icon(Icons.chat_bubble_outline),
                    label: Text(
                      _answer != null
                          ? 'Ask follow-up'
                          : _usePlan
                          ? 'Explain with ChatGPT'
                          : 'Explain with API key',
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
