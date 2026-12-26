import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:fast_immutable_collections/fast_immutable_collections.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lichess_mobile/src/model/common/chess.dart';
import 'package:lichess_mobile/src/model/common/eval.dart';
import 'package:lichess_mobile/src/model/engine/practice_comment.dart';
import 'package:lichess_mobile/src/model/game/game.dart';
import 'package:lichess_mobile/src/model/game/offline_computer_game.dart';
import 'package:lichess_mobile/src/model/offline_computer/computer_analysis.dart';
import 'package:lichess_mobile/src/model/offline_computer/explain_position.dart';
import 'package:lichess_mobile/src/model/offline_computer/offline_computer_game_controller.dart';

void main() {
  final game = OfflineComputerGameState.initial(
    opponentSpec: const StockfishOpponentSpec(StockfishLevel.level1),
    playerSide: Side.black,
    practiceMode: true,
  ).game;
  final steps = [const GameStep(position: Chess.initial)];
  for (final uci in ['e2e4', 'e7e5', 'g1f3', 'g8f6', 'b1c3', 'b8c6', 'f1c4', 'f6e4', 'e1g1']) {
    final move = Move.parse(uci)!;
    final (position, san) = steps.last.position.makeSan(move);
    steps.add(GameStep(position: position, sanMove: SanMove(san, move)));
  }
  steps[7] = steps[7].copyWith(
    computerAnalysis: ComputerAnalysis(
      eval: CloudEval(
        position: steps[7].position,
        depth: 18,
        nodes: 20000,
        pvs: [
          PvData(moves: ['f6e4', 'c3e4', 'd7d5'].lock, cp: 0),
        ].lock,
      ),
    ),
  );
  steps[8] = steps[8].copyWith(
    computerAnalysis: const ComputerAnalysis(
      practiceComment: PracticeComment(verdict: MoveVerdict.goodMove),
    ),
  );
  final played = game.copyWith(steps: steps.lock);
  test('select the judged move after the computer replies and separate the two lines', () {
    final choices = ExplainPosition.choices(played, 9);
    expect(choices.first.label, 'You · 4... Nxe4');
    expect(choices.last.label, 'Computer · 5. O-O');
    final data = jsonDecode(choices.first.contextJson) as Map<String, dynamic>;
    expect(data['moveUci'], 'f6e4');
    expect(data['humanColor'], 'black');
    expect(data['practiceVerdict'], 'goodMove');
    expect(data['actualReplySan'], 'O-O');
    expect(data['engineContinuationAfterPlayedSan'], ['Nxe4', 'd5']);
    expect(data['beforeFen'], steps[7].position.fen);
    expect(data['afterFen'], steps[8].position.fen);
    expect(choices.first.contextJson, isNot(contains(played.id.toString())));
    expect(choices.last.contextJson, isNot(contains('practiceVerdict')));
  });
  test('history stops at the cursor and the recommendation is labeled', () {
    final choices = ExplainPosition.choices(played, 7);
    expect(choices.last.label, 'Best here · 4... Nxe4');
    expect(choices.last.line, 'Nxe4 Nxe4 d5');
    expect(choices.last.contextJson, isNot(contains('O-O')));
    expect(
      ExplainPosition.choices(played, 8).single.contextJson,
      isNot(contains('actualReplySan')),
    );
  });
  test('no context outside practice and no guessed lines when evaluations are missing', () {
    expect(ExplainPosition.choices(played.copyWith(practiceMode: false), 9), isEmpty);
    expect(ExplainPosition.choices(played, 0), isEmpty);
    expect(ExplainPosition.choices(played, 1).single.line, isNull);
  });
}
