import 'dart:math' as math;

const int kBaseMaxConcurrent = 5;
const int kHardMaxConcurrent = 20;

/// Builds selectable transfer concurrency options scaled dynamically by the
/// number of enabled upload bots (up to [hardMax]).
({int maxOption, int dynamicMax, List<int> options})
    buildConcurrentTransferOptions({
  int enabledBotCount = 0,
  int currentValue = 2,
  int baseMax = kBaseMaxConcurrent,
  int hardMax = kHardMaxConcurrent,
}) {
  final bots = math.max(0, enabledBotCount);
  final current = math.max(1, currentValue);
  final dynamicMax = math.min(hardMax, math.max(baseMax, bots));
  final maxOption = math.min(hardMax, math.max(dynamicMax, current));
  return (
    maxOption: maxOption,
    dynamicMax: dynamicMax,
    options: List<int>.generate(maxOption, (i) => i + 1, growable: false),
  );
}
