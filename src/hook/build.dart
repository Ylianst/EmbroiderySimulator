import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    if (![
      OS.windows,
      OS.linux,
      OS.macOS,
    ].contains(input.config.code.targetOS)) {
      return;
    }
    await CBuilder.library(
      name: 'h8_native',
      assetName: 'emulator/native_cpu_io.dart',
      sources: ['native/h8_native.cpp'],
      language: Language.cpp,
      std: 'c++17',
    ).run(input: input, output: output);
  });
}
