import 'package:material_ui/material_ui.dart';

import '../app/app_controller.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _repoController = TextEditingController();
  final _branchController = TextEditingController(text: 'main');
  final _tokenController = TextEditingController();
  final _passwordController = TextEditingController();
  final _passwordRepeatController = TextEditingController();
  bool _obscureToken = true;
  bool _obscurePassword = true;

  @override
  void dispose() {
    _repoController.dispose();
    _branchController.dispose();
    _tokenController.dispose();
    _passwordController.dispose();
    _passwordRepeatController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    await widget.controller.setup(
      repoUrl: _repoController.text,
      branch: _branchController.text,
      token: _tokenController.text,
      password: _passwordController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Scaffold(
      appBar: AppBar(title: const Text('Музыка')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              const Text(
                'Первичная настройка',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const Text(
                'Укажите приватный Git-репозиторий и пароль 7z. '
                'Каждый трек будет храниться в отдельном зашифрованном 7z-архиве.',
                style: TextStyle(color: Color(0xFF666666)),
              ),
              const SizedBox(height: 24),
              const _SectionTitle('Git'),
              TextFormField(
                controller: _repoController,
                decoration: const InputDecoration(
                  labelText: 'URL репозитория',
                  hintText: 'git@github.com:user/music.git или https://...',
                ),
                autocorrect: false,
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Укажите URL репозитория';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _branchController,
                decoration: const InputDecoration(labelText: 'Ветка'),
                autocorrect: false,
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Укажите ветку (по умолчанию main)';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _tokenController,
                obscureText: _obscureToken,
                decoration: InputDecoration(
                  labelText: 'PAT (токен GitHub)',
                  helperText: 'Для приватного GitHub: Fine-grained token, Contents: Read and write',
                  suffixIcon: IconButton(
                    tooltip: 'Показать или скрыть',
                    icon: Icon(
                      _obscureToken ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () =>
                        setState(() => _obscureToken = !_obscureToken),
                  ),
                ),
                autocorrect: false,
                enableSuggestions: false,
              ),
              const SizedBox(height: 24),
              const _SectionTitle('Шифрование треков'),
              TextFormField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: 'Пароль 7z',
                  helperText: 'Один пароль для всех media/<uuid>.7z; он же открывает архивы в 7z-клиенте',
                  suffixIcon: IconButton(
                    tooltip: 'Показать или скрыть',
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility
                          : Icons.visibility_off,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
                autocorrect: false,
                enableSuggestions: false,
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Введите пароль 7z';
                  }
                  if (value.contains('\n') || value.contains('\r')) {
                    return 'Пароль не должен содержать перевод строки';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _passwordRepeatController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Повторите пароль 7z',
                ),
                autocorrect: false,
                enableSuggestions: false,
                validator: (value) {
                  if (value != _passwordController.text) {
                    return 'Пароли не совпадают';
                  }
                  return null;
                },
              ),
              if (controller.lastError != null) ...[
                const SizedBox(height: 16),
                _ErrorCard(message: controller.lastError!),
              ],
              if (controller.progress != null) ...[
                const SizedBox(height: 16),
                _ProgressCard(progress: controller.progress!),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: controller.busy ? null : _submit,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                child: controller.busy
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Подключиться'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: Color(0xFF555555),
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBE8),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(message, style: const TextStyle(color: Color(0xFF9B2C1F))),
    );
  }
}

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.progress});
  final OperationProgress progress;
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(value: progress.fraction),
        const SizedBox(height: 6),
        Text(
          progress.stage,
          style: const TextStyle(color: Color(0xFF666666), fontSize: 13),
        ),
        if (progress.detail != null) ...[
          const SizedBox(height: 4),
          Text(
            progress.detail!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF888888), fontSize: 11),
          ),
        ],
      ],
    );
  }
}
