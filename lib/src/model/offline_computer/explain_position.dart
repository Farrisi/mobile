import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:lichess_mobile/src/model/common/eval.dart';
import 'package:lichess_mobile/src/model/game/offline_computer_game.dart';

/// Freeze the board at tap time. Never serialize the full game, player records or PGN tags.
class ExplainPosition {
  const ExplainPosition._(this.label, this.contextJson, this.line);

  final String label;
  final String contextJson;
  final String? line;

  static IList<ExplainPosition> choices(OfflineComputerGame game, int cursor) {
    if (!game.practiceMode || cursor < 0 || cursor >= game.steps.length) {
      return const IList.empty();
    }

    final steps = game.steps;
    final result = <ExplainPosition>[];
    final player = game.playerSide;

    // The verdict belongs to the human move even after the computer has replied. When browsing
    // the game, stop at the cursor so a later move never leaks into the position being explained.
    final humanIndex = steps[cursor].position.turn == player ? cursor - 1 : cursor;
    for (final index in [humanIndex, humanIndex + 1]) {
      if (index < 1 || index > cursor) continue;
      final before = steps[index - 1];
      final after = steps[index];
      final move = after.sanMove!;
      final byPlayer = before.position.turn == player;
      final verdict = after.computerAnalysis?.practiceComment;
      final pre = before.computerAnalysis?.eval;
      final post = after.computerAnalysis?.eval;
      final priorLines = _lines(pre, before.position);
      final replies = _lines(post, after.position);
      // When the played move is in the original principal variations Lichess skips a second
      // analysis. Use the rest of that matching line as the continuation.
      final matching = priorLines.where((pv) => pv.san.first == move.san).firstOrNull;
      final reply = replies.firstOrNull?.san ?? matching?.san.skip(1).toList();
      final best = priorLines.firstOrNull;
      final actor = byPlayer ? 'You' : 'Computer';
      final label = '$actor · ${_number(before.position)} ${move.san}';
      final payload = <String, Object?>{
        'variant': game.meta.variant.name,
        'humanColor': player.name,
        'startFen': steps.first.position.fen,
        'historySanThroughMove': [for (final step in steps.skip(1).take(index)) step.sanMove!.san],
        'beforeFen': before.position.fen,
        'afterFen': after.position.fen,
        'mover': before.position.turn.name,
        'moveSan': move.san,
        'moveUci': move.move.uci,
        if (verdict != null) ...{
          'practiceVerdict': verdict.verdict.name,
          'bookMove': verdict.isBookMove,
          'suggestionSan': ?verdict.moveSuggestion?.san,
        },
        if (index < cursor) 'actualReplySan': steps[index + 1].sanMove!.san,
        'scoreBeforeWhitePov': ?best?.score,
        'scoreAfterWhitePov':
            ?(verdict?.evalAfter ?? replies.firstOrNull?.score ?? matching?.score),
        if (priorLines.isNotEmpty)
          'beforeLines': [
            for (final pv in priorLines.take(3)) {'san': pv.san, 'scoreWhitePov': pv.score},
          ],
        if (reply != null && reply.isNotEmpty) 'engineContinuationAfterPlayedSan': reply,
      };
      result.add(
        ExplainPosition._(
          label,
          jsonEncode(payload),
          reply == null || reply.isEmpty ? null : [move.san, ...reply].join(' '),
        ),
      );
    }

    final current = steps[cursor];
    final position = current.position;
    if (position.turn == player && !game.finished) {
      final best = _lines(current.computerAnalysis?.eval, position).firstOrNull;
      if (best != null) {
        result.add(
          ExplainPosition._(
            'Best here · ${_number(position)} ${best.san.first}',
            jsonEncode({
              'variant': game.meta.variant.name,
              'humanColor': player.name,
              'beforeFen': position.fen,
              'startFen': steps.first.position.fen,
              'historySanBeforeMove': [
                for (final step in steps.skip(1).take(cursor)) step.sanMove!.san,
              ],
              'recommendedMoveSan': best.san.first,
              'engineLineIncludingRecommendationSan': best.san,
              'scoreWhitePov': best.score,
            }),
            best.san.join(' '),
          ),
        );
      }
    }
    return result.toIList();
  }

  static String _number(Position p) => '${p.fullmoves}${p.turn == Side.white ? "." : "..."}';

  static List<({List<String> san, String score})> _lines(ClientEval? eval, Position position) {
    if (eval == null || eval.position.fen != position.fen) return [];
    return [
      for (final pv in eval.pvs)
        if (pv.sanMoves(position) case final san when san.isNotEmpty)
          (san: san, score: pv.evalString),
    ];
  }
}
