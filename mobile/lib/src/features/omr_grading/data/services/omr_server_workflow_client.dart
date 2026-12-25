import '../../../../core/backend/backend_gateway.dart';
import '../../../auth/domain/entities/auth_session.dart';

/// Small authenticated Edge Function client for the secure OMR lifecycle.
class OmrServerWorkflowClient {
  final BackendGateway _backend;

  const OmrServerWorkflowClient(this._backend);

  Future<Map<String, dynamic>> invoke({
    required AuthSession session,
    required String workflowName,
    required Map<String, dynamic> payload,
  }) async {
    if (!session.hasCloudToken || session.accessToken == null) {
      throw StateError('يلزم تسجيل الدخول السحابي لإكمال هذه العملية.');
    }
    _backend.auth.setSessionContext(
      sessionKey: session.sessionKey,
      activeInstitutionId: session.institutionId,
    );
    return _backend.workflows.invokeWorkflow(
      workflowName: workflowName,
      payload: <String, dynamic>{
        ...payload,
        'institution_id': session.institutionId,
      },
      accessToken: session.accessToken!,
    );
  }
}
