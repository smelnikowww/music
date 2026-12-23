import 'package:material_ui/material_ui.dart';

import '../app/app_controller.dart';

class CredentialsScreen extends StatefulWidget {
  const CredentialsScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<CredentialsScreen> createState() => _CredentialsScreenState();
}

class _CredentialsScreenState extends State<CredentialsScreen> {
  final _passwordController = TextEditingController();
  final _tokenController = TextEditingController();
  bool _obscurePassword = true;

  @override
  void dispose() {
    _passwordController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    await widget.controller.submitCredentials(
      password: _passwordController.text,
      token: _tokenController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return Scaffold(
      appBar: AppBar(title: const Text('Музыка')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
          children: [
            const Icon(Icons.library_music_outlined, size: 56),
            const SizedBox(height: 16),
            const Text(
              'Вход в музыкальную библиотеку',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            const Text(
              'Системное хранилище секретов недоступно или пароль не сохранён. '
              'Введите пароль 7z и PAT для этой сессии.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF666666)),
            ),
            if (controller.vaultWarning != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF6E5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  controller.vaultWarning!,
                  style: const TextStyle(
                    color: Color(0xFF7A5200),
                    fontSize: 13,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 20),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: 'Пароль 7z',
                suffixIcon: IconButton(
                  tooltip: 'Показать или скрыть',
                  icon: Icon(
                    _obscurePassword ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tokenController,
              decoration: const InputDecoration(
                labelText: 'PAT (токен GitHub)',
              ),
              autocorrect: false,
              enableSuggestions: false,
            ),
            if (controller.lastError != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFEBE8),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  controller.lastError!,
                  style: const TextStyle(color: Color(0xFF9B2C1F)),
                ),
              ),
            ],
            const SizedBox(height: 20),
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
                  : const Text('Открыть'),
            ),
          ],
        ),
      ),
    );
  }
}
