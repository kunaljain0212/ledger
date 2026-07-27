import '../../domain/statements.dart';
import '../statement_catchup.dart';
import 'firestore_refs.dart';
import 'statement_writer.dart';

/// Firestore implementation of [StatementCatchupGateway]. Freezing goes through
/// the atomic [StatementWriter].
class FirestoreStatementCatchupGateway implements StatementCatchupGateway {
  FirestoreStatementCatchupGateway(this.refs, this.statements);
  final FirestoreRefs refs;
  final StatementWriter statements;

  @override
  Future<bool> statementExists(String id) async {
    final snap = await refs.cardStatements.doc(id).get();
    return snap.exists;
  }

  @override
  Future<void> createStatement(PlannedStatement planned) =>
      statements.create(planned);
}
