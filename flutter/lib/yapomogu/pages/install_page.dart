import 'package:flutter/material.dart';
import '../theme.dart';

/// First screen of a non-installed (portable) copy. GPO installs are silent
/// and never show it.
class YapomoguInstallPage extends StatefulWidget {
  final Future<void> Function({required bool desktopIcon}) onInstall;
  final bool isUpgrade; // an older version is installed: update it in place
  const YapomoguInstallPage({super.key, required this.onInstall, this.isUpgrade = false});

  @override
  State<YapomoguInstallPage> createState() => _YapomoguInstallPageState();
}

class _YapomoguInstallPageState extends State<YapomoguInstallPage> {
  bool _desktopIcon = true;
  bool _installing = false;

  Future<void> _install() async {
    setState(() => _installing = true);
    await widget.onInstall(desktopIcon: _desktopIcon);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF6FAEC),
      body: Center(
        child: Container(
          width: 400,
          padding: const EdgeInsets.fromLTRB(34, 30, 34, 30),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [BoxShadow(color: const Color(0xFF107031).withOpacity(.14), blurRadius: 64, offset: const Offset(0, 24))],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Center(child: YpLogo(width: 180)),
              const SizedBox(height: 22),
              Text(widget.isUpgrade ? 'Обновление агента' : 'Установка агента',
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: YpColors.text)),
              const SizedBox(height: 6),
              Text(
                widget.isUpgrade
                    ? 'На компьютере установлена более старая версия агента. Обновите её — настройки и регистрация сохранятся.'
                    : 'Агент нужен, чтобы IT-отдел мог помочь вам: чат, заявки и удалённый доступ по вашему разрешению. '
                        'Агент будет запускаться вместе с Windows.',
                style: const TextStyle(fontSize: 13, color: Color(0xFF5C685A), height: 1.5),
              ),
              const SizedBox(height: 16),
              CheckboxListTile(
                value: _desktopIcon,
                onChanged: _installing ? null : (v) => setState(() => _desktopIcon = v ?? true),
                title: const Text('Ярлык на рабочем столе', style: TextStyle(fontSize: 13)),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 42,
                child: ElevatedButton(
                  onPressed: _installing ? null : _install,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: YpColors.lime,
                    foregroundColor: YpColors.onLime,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
                  ),
                  child: Text(_installing
                          ? (widget.isUpgrade ? 'Обновляем…' : 'Устанавливаем…')
                          : (widget.isUpgrade ? 'Обновить' : 'Установить'),
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                ),
              ),
              if (_installing) ...[
                const SizedBox(height: 10),
                const Text('Windows может попросить разрешение на установку — нажмите «Да».',
                    style: TextStyle(fontSize: 12, color: Color(0xFF5C685A))),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
