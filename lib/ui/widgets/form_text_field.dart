import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../native_text_input.dart';
import '../app_scope.dart';
import 'focus_ring.dart';
import 'group_card.dart';

class FormTextField extends StatelessWidget {
  const FormTextField({
    super.key,
    required this.controller,
    required this.decoration,
    this.focusNode,
    this.obscure = false,
    this.url = false,
    this.multiline = false,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.maxLength,
    this.onSubmitted,
    this.onChanged,
  });
  final TextEditingController controller;
  final InputDecoration decoration;
  final FocusNode? focusNode;
  final bool obscure;
  final bool url;
  final bool multiline;
  final bool enabled;

  /// 只读（忙碌提交中）：保持可聚焦不掉焦，只拦编辑；
  /// enabled:false 会把正聚焦的输入框焦点收走掉回 scope。
  final bool readOnly;
  final bool autofocus;
  final int? maxLength;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;

  /// 调用方只给 label/hint 时补玻璃输入框样式（填充/描边/圆角 16）；
  /// 调用方已写 border/filled 的保持原样。
  InputDecoration _styled(BuildContext context) {
    if (decoration.border != null || decoration.filled != null) {
      return decoration;
    }
    final theme = glassOverlayTheme(context).inputDecorationTheme;
    return decoration.copyWith(
      filled: theme.filled,
      fillColor: theme.fillColor,
      hintStyle: decoration.hintStyle ?? theme.hintStyle,
      labelStyle: decoration.labelStyle ?? theme.labelStyle,
      floatingLabelStyle:
          decoration.floatingLabelStyle ?? theme.floatingLabelStyle,
      helperStyle: decoration.helperStyle ?? theme.helperStyle,
      contentPadding: decoration.contentPadding ?? theme.contentPadding,
      border: theme.border,
      enabledBorder: theme.enabledBorder,
      focusedBorder: theme.focusedBorder,
      disabledBorder: theme.disabledBorder,
    );
  }

  @override
  Widget build(BuildContext context) =>
      AppScope.of(context).television &&
          defaultTargetPlatform == TargetPlatform.android
      ? _TelevisionTextField(field: this)
      : TextField(
          controller: controller,
          focusNode: focusNode,
          enabled: enabled,
          readOnly: readOnly,
          autofocus: autofocus,
          obscureText: obscure,
          minLines: !obscure && multiline ? 2 : 1,
          maxLines: !obscure && multiline ? 4 : 1,
          keyboardType: !obscure && multiline
              ? TextInputType.multiline
              : url
              ? TextInputType.url
              : null,
          enableSuggestions: !obscure && !url && !multiline,
          autocorrect: !obscure && !url && !multiline,
          inputFormatters: [
            if (maxLength != null) LengthLimitingTextInputFormatter(maxLength),
          ],
          onSubmitted: onSubmitted,
          onChanged: onChanged,
          decoration: _styled(context),
        );
}

class _TelevisionTextField extends StatefulWidget {
  const _TelevisionTextField({required this.field});
  final FormTextField field;

  @override
  State<_TelevisionTextField> createState() => _TelevisionTextFieldState();
}

class _TelevisionTextFieldState extends State<_TelevisionTextField> {
  /// 与 NativeTextInput 同一条通道：预检 IME 可用性、拦截
  /// 原生侧的 unavailable 回调（NativeTextInput 只认
  /// changed/done）。通道名与消息格式须与 native_text_input
  /// 及 TextInputBridge 保持一致。
  static const _channel = MethodChannel('duanju/text_input');

  final _focus = FocusNode();
  var _editing = false;
  var _opening = false;

  FormTextField get _field => widget.field;
  FocusNode get _focusNode => _field.focusNode ?? _focus;

  @override
  void didUpdateWidget(_TelevisionTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_editing && (!_field.enabled || _field.readOnly)) {
      // stop 会清掉回调、onDone 不再回来，编辑态必须自己复位，
      // 否则光标假装还在编辑、再点也进不去。
      _editing = false;
      NativeTextInput.stop();
    }
  }

  @override
  void dispose() {
    if (_editing) NativeTextInput.stop();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String text) {
    if (!mounted) return;
    _field.controller.text = text;
    _field.onChanged?.call(text);
  }

  void _restoreFocus({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_field.enabled) return;
      final primary = FocusManager.instance.primaryFocus;
      // 原生编辑结束时焦点若已被别处接走（如提交后跳转）不抢；
      // 兜底键盘关闭后焦点在已销毁的键上，必须还回输入框。
      if (force || primary == null || primary == _focusNode) {
        _focusNode.requestFocus();
      }
    });
  }

  void _done(String text, bool submit) {
    if (!mounted) return;
    setState(() => _editing = false);
    _field.controller.text = text;
    _field.onChanged?.call(text);
    if (submit) _field.onSubmitted?.call(text);
    _restoreFocus();
  }

  Future<void> _edit() async {
    if (_editing || _opening || !_field.enabled || _field.readOnly) return;
    _opening = true;
    var available = false;
    try {
      available =
          await _channel
              .invokeMethod<bool>('available')
              .timeout(const Duration(seconds: 2)) ??
          false;
    } catch (_) {
      // 通道异常/旧桥接：按无 IME 走兜底，不能困焦点。
      available = false;
    }
    if (!mounted) {
      _opening = false;
      return;
    }
    if (!available) {
      await _fallback();
      _opening = false;
      return;
    }
    _opening = false;
    _startNative();
  }

  void _startNative() {
    setState(() => _editing = true);
    NativeTextInput.start(
      _field.controller.text,
      search: false,
      password: _field.obscure,
      url: _field.url,
      multiline: !_field.obscure && _field.multiline,
      maxLength: _field.maxLength,
      onChanged: _changed,
      onDone: _done,
    );
    // NativeTextInput.start 已同步装好它自己的 handler；
    // 这里换成能认 unavailable 的版本，changed/done 语义不变。
    // 有 IME 但弹不出来时原生侧发 unavailable，改走字母键盘，
    // 焦点不留在看不见的隐藏输入框上。
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'changed' when call.arguments is String:
          _changed(call.arguments as String);
        case 'done' when call.arguments is Map:
          _channel.setMethodCallHandler(null);
          final arguments = call.arguments as Map;
          _done(
            arguments['text'] is String ? arguments['text'] as String : '',
            arguments['submit'] == true,
          );
        case 'unavailable':
          _channel.setMethodCallHandler(null);
          if (!mounted) return;
          setState(() => _editing = false);
          await _fallback();
      }
    });
  }

  /// 无 IME 兜底：字母键盘弹窗。输入实时回写（搜索即时过滤
  /// 与原生键盘一致），取消/返回还原原文，确定才提交。
  Future<void> _fallback() async {
    if (!mounted) return;
    final original = _field.controller.text;
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _FallbackKeyboard(
        field: _field,
        initial: original,
        onChanged: _changed,
      ),
    );
    if (!mounted) return;
    if (result == null) {
      _field.controller.text = original;
      _field.onChanged?.call(original);
    } else {
      _field.controller.text = result;
      _field.onChanged?.call(result);
      _field.onSubmitted?.call(result);
    }
    _restoreFocus(force: true);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_field.controller, _focusNode]),
    builder: (context, _) {
      final text = _field.controller.text;
      return InkWell(
        focusNode: _focusNode,
        autofocus: _field.autofocus,
        canRequestFocus: _field.enabled,
        focusColor: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        onTap: _field.enabled ? () => unawaited(_edit()) : null,
        // readOnly 时 onTap 仍非空保焦，_edit 内拦编辑。
        child: InputDecorator(
          decoration: _field._styled(context).copyWith(enabled: _field.enabled),
          isFocused: _focusNode.hasFocus,
          isEmpty: text.isEmpty,
          child: Text.rich(
            TextSpan(
              text: _field.obscure ? '•' * text.length : text,
              children: [
                if (_editing)
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Container(
                      width: 2,
                      height: 18,
                      margin: const EdgeInsets.only(left: 1),
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
              ],
            ),
            maxLines: !_field.obscure && _field.multiline ? 4 : 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
      );
    },
  );
}

/// 无 IME 时的兜底键盘：字母/数字/常用符号（网址、配置地址、
/// 拼音首字母搜索都够用），遥控方向键移动、确认输入。
/// 中文仍需系统输入法，弹窗里明说，不让用户对着空白猜。
class _FallbackKeyboard extends StatefulWidget {
  const _FallbackKeyboard({
    required this.field,
    required this.initial,
    required this.onChanged,
  });
  final FormTextField field;
  final String initial;
  final ValueChanged<String> onChanged;

  @override
  State<_FallbackKeyboard> createState() => _FallbackKeyboardState();
}

class _FallbackKeyboardState extends State<_FallbackKeyboard> {
  static const _rows = ['1234567890', 'qwertyuiop', 'asdfghjkl', 'zxcvbnm'];
  static const _symbols = ['.', '/', ':', '-', '_', '@', '#', '?', '&', '='];

  late String _text = widget.initial;
  var _upper = false;

  void _set(String next) {
    final maxLength = widget.field.maxLength;
    if (maxLength != null && next.length > maxLength) {
      next = next.substring(0, maxLength);
    }
    setState(() => _text = next);
    widget.onChanged(next);
  }

  void _append(String char) => _set(_text + char);

  void _backspace() {
    if (_text.isEmpty) return;
    final runes = _text.runes.toList()..removeLast();
    _set(String.fromCharCodes(runes));
  }

  Widget _key(
    Widget child, {
    required VoidCallback onPressed,
    bool autofocus = false,
    bool filled = false,
    int flex = 1,
  }) => Expanded(
    flex: flex,
    child: FocusRing(
      radius: 10,
      scale: 1,
      child: filled
          ? FilledButton(
              autofocus: autofocus,
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 44),
              ),
              child: child,
            )
          : OutlinedButton(
              autofocus: autofocus,
              onPressed: onPressed,
              style: OutlinedButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 44),
              ),
              child: child,
            ),
    ),
  );

  Widget _charKey(String char, {bool autofocus = false}) {
    final shown = _upper ? char.toUpperCase() : char;
    return _key(
      Text(shown, style: const TextStyle(fontSize: 16)),
      autofocus: autofocus,
      onPressed: () => _append(shown),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final field = widget.field;
    final title = field.decoration.labelText;
    final multiline = !field.obscure && field.multiline;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                if (title != null)
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                Text(
                  tr('本机没有可用的输入法，已切换到字母键盘'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _text.isEmpty
                        ? (field.decoration.hintText ?? '')
                        : field.obscure
                        ? '•' * _text.length
                        : _text,
                    maxLines: multiline ? 3 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: _text.isEmpty
                          ? theme.colorScheme.onSurfaceVariant
                          : null,
                    ),
                  ),
                ),
                for (final (row, keys) in _rows.indexed)
                  Row(
                    spacing: 6,
                    children: [
                      for (final (column, char) in keys.split('').indexed)
                        _charKey(char, autofocus: row == 0 && column == 0),
                    ],
                  ),
                Row(
                  spacing: 6,
                  children: [
                    for (final symbol in _symbols)
                      _key(
                        Text(symbol, style: const TextStyle(fontSize: 16)),
                        onPressed: () => _append(symbol),
                      ),
                  ],
                ),
                Row(
                  spacing: 6,
                  children: [
                    _key(
                      Text(
                        _upper ? 'a/A' : 'A/a',
                        style: const TextStyle(fontSize: 15),
                      ),
                      flex: 2,
                      onPressed: () => setState(() => _upper = !_upper),
                    ),
                    _key(
                      Text(tr('空格')),
                      flex: 3,
                      onPressed: () => _append(' '),
                    ),
                    _key(
                      const Icon(Icons.backspace_outlined, size: 20),
                      onPressed: _backspace,
                    ),
                    if (multiline)
                      _key(
                        const Icon(Icons.keyboard_return_rounded, size: 20),
                        onPressed: () => _append('\n'),
                      ),
                    _key(Text(tr('清空')), flex: 2, onPressed: () => _set('')),
                    _key(
                      Text(tr('取消')),
                      flex: 2,
                      onPressed: () => Navigator.pop(context),
                    ),
                    _key(
                      Text(tr('确定')),
                      flex: 2,
                      filled: true,
                      onPressed: () => Navigator.pop(context, _text),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
