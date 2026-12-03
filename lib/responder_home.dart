import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'api_service.dart';
import 'responder_login.dart';
import 'profile.dart';
import 'incident_locations.dart';
import 'safety_tips.dart';
import 'route_map.dart';
import 'navigation_screen.dart';
import 'incident_resolution.dart';
import 'add_evacuation.dart';
import 'evacuation_centers.dart';
import 'resident_logs_screen.dart';
import 'cleared_alerts.dart';
import 'incident_alert_service.dart';
import 'phone_call.dart';
import 'team_report.dart';

// Same gradient as the citizen app's home header — kept identical so both
// apps in the ResQPulse family read as one product.
const Color _gradientTop = Color(0xFF00308F);
const Color _gradientBottom = Color(0xFF1A5DC8);

const Color _critRedTop = Color(0xFFE53935);
const Color _critRedBottom = Color(0xFFC62828);

class ResponderHomeScreen extends StatefulWidget {
  const ResponderHomeScreen({super.key});

  @override
  State<ResponderHomeScreen> createState() => _ResponderHomeScreenState();
}

class _ResponderHomeScreenState extends State<ResponderHomeScreen>
    with WidgetsBindingObserver, RouteAware {
  Map<String, dynamic>? _responder;
  bool _isLoading = true;

  List<dynamic> _incidents = [];
  bool _incidentsLoading = true;
  String? _incidentsError;

  /// Goes up whenever the incident list (or its loading/error state)
  /// changes. The screens opened from here (Active Incidents, Accepted
  /// Missions, Critical Alerts, Incident Locations) rebuild on it and read
  /// the list again through [_feedOf] — they used to keep the copy they
  /// were opened with: opened while the list was loading they spun
  /// forever, and pulling to refresh didn't show new incidents.
  final ValueNotifier<int> _incidentsVersion = ValueNotifier<int>(0);

  /// The load in progress, so a new alert, coming back to the app and
  /// coming back to Home at the same moment make one request, not three.
  Future<void>? _incidentsRequest;

  // MSWD's home screen shows a Recent Alerts card where the Critical
  // Alerts section normally goes (see build() below) — same card the
  // citizen app's home.dart uses. This key lets pull-to-refresh on the
  // whole screen also trigger that card's own alerts fetch, same as
  // the citizen app does.
  final GlobalKey<_RecentAlertsCardState> _alertsCardKey = GlobalKey();

  /// Opens Disaster Alerts. Back here, alerts cleared there are gone from
  /// the Recent Alerts card too (MSWD only).
  void _openDisasterAlerts() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const _DisasterAlertsScreen()),
    ).then((_) => _alertsCardKey.currentState?.refresh(showSpinner: false));
  }

  @override
  void initState() {
    super.initState();
    _loadResponder();
    _loadIncidents();
    // Re-register in case the FCM token rotated since the last session
    // (this can happen after app reinstalls or Firebase-side refreshes).
    ApiService.registerPushToken();

    // The list reloads by itself: on every incident push, when the app
    // comes back to the front, and when you come back to Home (see
    // didPopNext). Before, it only changed when you pulled to refresh.
    WidgetsBinding.instance.addObserver(this);
    IncidentAlertService.incidentPushes.addListener(_onIncidentPush);
    IncidentAlertService.incidentToOpen.addListener(_openRequestedIncident);
    // The app was opened from an incident notification.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _openRequestedIncident(),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null)
      IncidentAlertService.routeObserver.subscribe(this, route);
  }

  @override
  void dispose() {
    IncidentAlertService.routeObserver.unsubscribe(this);
    IncidentAlertService.incidentPushes.removeListener(_onIncidentPush);
    IncidentAlertService.incidentToOpen.removeListener(_openRequestedIncident);
    WidgetsBinding.instance.removeObserver(this);
    _incidentsVersion.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _loadIncidents(quiet: true);
  }

  /// Back on Home from any screen — a mission accepted, a report sent or
  /// a decline shows right away.
  @override
  void didPopNext() => _loadIncidents(quiet: true);

  void _onIncidentPush() => _loadIncidents(quiet: true);

  /// View on the ringing screen, or tapping an incident notification:
  /// reload, then open that incident (or Active Incidents when the push
  /// didn't say which one, or it's not in the list).
  Future<void> _openRequestedIncident() async {
    final id = IncidentAlertService.incidentToOpen.value;
    if (id == null || !mounted) return;
    IncidentAlertService.incidentToOpen.value = null;

    await _loadIncidents(quiet: true);
    if (!mounted) return;

    Map<String, dynamic>? incident;
    for (final i in _incidents) {
      if (i is Map && '${i['id']}' == '$id') {
        incident = Map<String, dynamic>.from(i);
        break;
      }
    }
    if (incident != null) {
      _openDetail(incident);
    } else if ((_responder?['agency'] ?? '') != 'MSWD') {
      _openActiveIncidents();
    }
  }

  void _openDetail(Map<String, dynamic> incident) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _IncidentDetailScreen(incident: incident),
      ),
    );
  }

  void _openActiveIncidents() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _IncidentListScreen(
          title: 'Active Incidents',
          subtitle: 'Assigned to your agency and not yet accepted by you.',
          incidents: _activeIncidentsNotAccepted,
          live: () => _feedOf(_activeIncidentsNotAccepted),
          changes: _incidentsVersion,
          isLoading: _incidentsLoading,
          errorMessage: _incidentsError,
          onRetry: _loadIncidents,
          emptyIcon: Icons.task_alt,
          emptyMessage: 'No active incidents right now.',
        ),
      ),
    );
  }

  /// [items] as the screens opened from here see them, with the list's
  /// current loading/error state.
  IncidentFeed _feedOf(List<dynamic> items) =>
      (items: items, isLoading: _incidentsLoading, error: _incidentsError);

  Future<void> _loadResponder() async {
    final cached = await ApiService.getResponder();
    if (mounted && cached != null) {
      setState(() {
        _responder = cached;
        _isLoading = false;
      });
    }

    final result = await ApiService.getResponderMe();
    if (!mounted) return;
    if (result.success) {
      setState(() {
        _responder = result.data;
        _isLoading = false;
      });
    } else if (result.sessionExpired) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => const ResponderLoginScreen()),
        (route) => false,
      );
    } else if (_isLoading) {
      // No signal or a server error: stay signed in and show what's saved.
      // Pulling to refresh with no signal used to sign the responder out.
      setState(() => _isLoading = false);
    }
  }

  /// Loads the incident list. [quiet]: keeps what's on screen while it
  /// loads (a new alert, coming back to Home) instead of a spinner, and
  /// keeps it if the load fails.
  Future<void> _loadIncidents({bool quiet = false}) {
    return _incidentsRequest ??= _fetchIncidents(
      quiet: quiet,
    ).whenComplete(() => _incidentsRequest = null);
  }

  Future<void> _fetchIncidents({required bool quiet}) async {
    if (!quiet) {
      setState(() {
        _incidentsLoading = true;
        _incidentsError = null;
      });
      _incidentsVersion.value++;
    }
    final result = await ApiService.getAssignedIncidents();
    if (!mounted) return;
    setState(() {
      if (result.success) {
        _incidents = result.data as List<dynamic>;
        _incidentsError = null;
      } else if (!quiet || _incidents.isEmpty) {
        _incidentsError = result.error;
      }
      _incidentsLoading = false;
    });
    _incidentsVersion.value++;
  }

  Future<void> _refreshAll() async {
    await Future.wait([
      _loadResponder(),
      _loadIncidents(),
      // Only ever mounted for MSWD (see build() below) — null, and a
      // no-op, for every other agency.
      _alertsCardKey.currentState?.refresh() ?? Future.value(),
    ]);
  }

  Future<void> _handleLogout() async {
    await ApiService.responderLogout();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const ResponderLoginScreen()),
      (route) => false,
    );
  }

  // ── Derived lists ────────────────────────────────────────────────

  static const Map<String, int> _priorityRank = {
    'critical': 0,
    'high': 1,
    'moderate': 2,
    'low': 3,
  };

  /// Resolved, or the team's report is with MDRRMO for review —
  /// either way there's nothing left to do on it (it's in Report History).
  /// The server already leaves both out of the list; this keeps a stale
  /// copy from showing them.
  static bool _isDone(dynamic i) =>
      i['status'] == 'resolved' || i['status'] == 'for_review';

  /// Everything currently assigned to this responder's agency that
  /// hasn't been resolved yet. This now powers BOTH "Active Incidents"
  /// AND "Incident Locations" — SOS Emergency reports are included here,
  /// so the map/list shows every unresolved incident, not just non-SOS
  /// ones.
  ///
  /// Sorted so critical-priority incidents always show first (then high,
  /// moderate, low, and finally anything with no priority set). Incidents
  /// that share a priority keep their original relative order from the
  /// API (most-recent-first) — done via an index-based sort since Dart's
  /// List.sort isn't guaranteed stable.
  List<dynamic> get _activeIncidents {
    final list = _incidents.where((i) => !_isDone(i)).toList();

    final indexed = list.asMap().entries.toList()
      ..sort((a, b) {
        final rankA = _priorityRank[a.value['priority']] ?? 4;
        final rankB = _priorityRank[b.value['priority']] ?? 4;
        if (rankA != rankB) return rankA.compareTo(rankB);
        return a.key.compareTo(b.key);
      });

    return indexed.map((e) => e.value).toList();
  }

  /// "Active Incidents" list — [_activeIncidents] minus any mission THIS
  /// responder has already accepted (or joined as backup on). Once you
  /// accept, the incident moves to "Accepted Missions" instead of also
  /// sitting in this to-do list. [_activeIncidents] itself stays
  /// unfiltered because "Incident Locations" should keep every pin on
  /// the map, accepted or not.
  List<dynamic> get _activeIncidentsNotAccepted {
    final myId = _responder?['id'];
    if (myId == null) return _activeIncidents;

    return _activeIncidents.where((i) {
      final responders = (i['responders'] as List<dynamic>?) ?? const [];
      return !responders.any((r) => r is Map && r['id'] == myId);
    }).toList();
  }

  List<dynamic> get _criticalIncidents => _incidents
      .where((i) => i['priority'] == 'critical' && !_isDone(i))
      .toList();

  /// Missions THIS responder has personally accepted (or joined as
  /// backup on) and that aren't resolved yet — distinct from "Active
  /// Incidents" above, which is everything assigned to the whole
  /// agency regardless of who (if anyone) has accepted it.
  List<dynamic> get _acceptedMissions {
    final myId = _responder?['id'];
    if (myId == null) return const [];

    return _incidents.where((i) {
      if (_isDone(i)) return false;
      final responders = (i['responders'] as List<dynamic>?) ?? const [];
      return responders.any((r) => r is Map && r['id'] == myId);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.light);

    final String name = _responder?['full_name'] ?? 'Responder';
    final String agency = _responder?['agency'] ?? '';
    final String unit = _responder?['unit_station'] ?? '';

    // MSWD doesn't respond to incidents — their home screen skips every
    // response-workflow tile (Active Incidents, Report History, Accepted
    // Missions, Critical Alerts) and instead surfaces evacuation-center
    // management alongside the informational tiles everyone gets.
    final bool isMswd = agency == 'MSWD';

    if (_isLoading && _responder == null) {
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(child: CircularProgressIndicator(color: _gradientTop)),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          _Header(name: name, agency: agency, unit: unit),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refreshAll,
              color: _gradientTop,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _SectionTitle('Quick Access'),
                    const SizedBox(height: 12),
                    GridView.count(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      crossAxisCount: 3,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      childAspectRatio: 0.92,
                      children: isMswd
                          ? [
                              _QuickTile(
                                label: 'Safety\nTips',
                                icon: Icons.lightbulb_outline,
                                iconColor: const Color(0xFFF9A825),
                                bgColor: const Color(0xFFFFFDE7),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const SafetyTipsScreen(),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Incident\nLocations',
                                icon: Icons.location_on_outlined,
                                iconColor: const Color(0xFF1565C0),
                                bgColor: const Color(0xFFE3F2FD),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => IncidentLocationsScreen(
                                      // All non-resolved incidents,
                                      // including SOS.
                                      incidents: _activeIncidents,
                                      live: () => _feedOf(_activeIncidents),
                                      changes: _incidentsVersion,
                                      isLoading: _incidentsLoading,
                                      errorMessage: _incidentsError,
                                      onRetry: _loadIncidents,
                                      onOpenDetail: _openDetail,
                                    ),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Disaster\nAlerts',
                                icon: Icons.campaign_outlined,
                                iconColor: const Color(0xFF6A1B9A),
                                bgColor: const Color(0xFFF3E5F5),
                                onTap: _openDisasterAlerts,
                              ),
                              _QuickTile(
                                label: 'Evacuation\nCenters',
                                icon: Icons.home_work_outlined,
                                iconColor: const Color(0xFF2E7D32),
                                bgColor: const Color(0xFFE8F5E9),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const ResponderEvacuationCentersScreen(
                                          isMswd: true,
                                        ),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Add\nEvac. Center',
                                icon: Icons.add_home_work_outlined,
                                iconColor: const Color(0xFF00897B),
                                bgColor: const Color(0xFFE0F2F1),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const AddEvacuationCenterScreen(),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Resident\nLogs',
                                icon: Icons.how_to_reg_outlined,
                                iconColor: const Color(0xFF6D28D9),
                                bgColor: const Color(0xFFEDE9FE),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const ResidentLogsScreen(),
                                  ),
                                ),
                              ),
                            ]
                          : [
                              _QuickTile(
                                label: 'Safety\nTips',
                                icon: Icons.lightbulb_outline,
                                iconColor: const Color(0xFFF9A825),
                                bgColor: const Color(0xFFFFFDE7),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => const SafetyTipsScreen(),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Active\nIncidents',
                                icon: Icons.assignment_late_outlined,
                                iconColor: const Color(0xFFD32F2F),
                                bgColor: const Color(0xFFFFEBEE),
                                badgeCount: _activeIncidentsNotAccepted.length,
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => _IncidentListScreen(
                                      title: 'Active Incidents',
                                      subtitle:
                                          'Assigned to your agency and not yet accepted by you.',
                                      incidents: _activeIncidentsNotAccepted,
                                      live: () =>
                                          _feedOf(_activeIncidentsNotAccepted),
                                      changes: _incidentsVersion,
                                      isLoading: _incidentsLoading,
                                      errorMessage: _incidentsError,
                                      onRetry: _loadIncidents,
                                      emptyIcon: Icons.task_alt,
                                      emptyMessage:
                                          'No active incidents right now.',
                                    ),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Report\nHistory',
                                icon: Icons.fact_check_outlined,
                                iconColor: const Color(0xFF2E7D32),
                                bgColor: const Color(0xFFE8F5E9),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        const _ReportHistoryScreen(),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Incident\nLocations',
                                icon: Icons.location_on_outlined,
                                iconColor: const Color(0xFF1565C0),
                                bgColor: const Color(0xFFE3F2FD),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => IncidentLocationsScreen(
                                      // All non-resolved incidents,
                                      // including SOS.
                                      incidents: _activeIncidents,
                                      live: () => _feedOf(_activeIncidents),
                                      changes: _incidentsVersion,
                                      isLoading: _incidentsLoading,
                                      errorMessage: _incidentsError,
                                      onRetry: _loadIncidents,
                                      onOpenDetail: _openDetail,
                                    ),
                                  ),
                                ),
                              ),
                              _QuickTile(
                                label: 'Disaster\nAlerts',
                                icon: Icons.campaign_outlined,
                                iconColor: const Color(0xFF6A1B9A),
                                bgColor: const Color(0xFFF3E5F5),
                                onTap: _openDisasterAlerts,
                              ),
                              _QuickTile(
                                label: 'Accepted\nMissions',
                                icon: Icons.task_alt_outlined,
                                iconColor: const Color(0xFF00897B),
                                bgColor: const Color(0xFFE0F2F1),
                                badgeCount: _acceptedMissions.length,
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => _IncidentListScreen(
                                      title: 'Accepted Missions',
                                      subtitle:
                                          'Missions you\'ve personally accepted or backed up.',
                                      incidents: _acceptedMissions,
                                      live: () => _feedOf(_acceptedMissions),
                                      changes: _incidentsVersion,
                                      isLoading: _incidentsLoading,
                                      errorMessage: _incidentsError,
                                      onRetry: _loadIncidents,
                                      emptyIcon: Icons.task_alt_outlined,
                                      emptyMessage:
                                          'You haven\'t accepted any missions yet.',
                                    ),
                                  ),
                                ),
                              ),
                            ],
                    ),

                    // ── Critical Alerts (MSWD gets Recent Alerts) ───
                    // MSWD doesn't respond to incidents, so the
                    // critical-priority dispatch section below (none of
                    // it is actionable for them) is swapped for a
                    // Recent Alerts card instead — the same card the
                    // citizen app shows at the bottom of its own home
                    // screen (see home.dart's _RecentAlertsCard) —
                    // so MSWD still has something informational down
                    // here instead of the screen just ending at the
                    // Quick Access grid.
                    if (isMswd) ...[
                      const SizedBox(height: 24),
                      _RecentAlertsCard(key: _alertsCardKey),
                    ] else ...[
                      const SizedBox(height: 28),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'CRITICAL ALERT',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1A1A2E),
                              letterSpacing: 0.3,
                            ),
                          ),
                          GestureDetector(
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => _IncidentListScreen(
                                  title: 'Critical Alerts',
                                  subtitle:
                                      'All open incidents flagged critical priority.',
                                  incidents: _criticalIncidents,
                                  live: () => _feedOf(_criticalIncidents),
                                  changes: _incidentsVersion,
                                  isLoading: _incidentsLoading,
                                  errorMessage: _incidentsError,
                                  onRetry: _loadIncidents,
                                  emptyIcon: Icons.shield_outlined,
                                  emptyMessage:
                                      'No critical alerts. All clear.',
                                ),
                              ),
                            ),
                            child: const Text(
                              'View All',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1565C0),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      if (_incidentsLoading)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 20),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: _gradientTop,
                            ),
                          ),
                        )
                      else if (_criticalIncidents.isEmpty)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(vertical: 26),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE8F5E9),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Column(
                            children: [
                              Icon(
                                Icons.shield_outlined,
                                color: Colors.green[400],
                                size: 30,
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'No critical alerts. All clear.',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.green[800],
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        ..._criticalIncidents
                            .take(3)
                            .map(
                              (incident) => Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: _CriticalAlertCard(
                                  incident: incident,
                                  onViewDetails: () => _openDetail(
                                    Map<String, dynamic>.from(incident as Map),
                                  ),
                                ),
                              ),
                            ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Header — responder identity, agency icon, and duty/date status.
// Time-based greeting + today's date instead of a static "Hello" that
// never changes; agency icon (PNP/BFP/SARS/HCU/MSWD) replaces the
// generic shield so the card actually reflects who's signed in.
// ══════════════════════════════════════════════════════════════════

class _Header extends StatelessWidget {
  final String name;
  final String agency;
  final String unit;

  const _Header({required this.name, required this.agency, required this.unit});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [_gradientTop, _gradientBottom],
        ),
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(28),
          bottomRight: Radius.circular(28),
        ),
        boxShadow: [
          BoxShadow(
            color: _gradientTop.withOpacity(0.25),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.18),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _agencyIcons[agency] ?? Icons.shield,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_greeting()}, $name',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          agency.isNotEmpty
                              ? '$agency${unit.isNotEmpty ? ' · $unit' : ''}'
                              : 'Response Team',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const ResponderProfileScreen(),
                      ),
                    ),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.18),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.person_outline,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: Color(0xFF4CD964),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 7),
                        const Text(
                          'On Duty',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _todayLabel(),
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Shared small widgets
// ══════════════════════════════════════════════════════════════════

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.bold,
        color: Color(0xFF1A1A2E),
      ),
    );
  }
}

class _QuickTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color iconColor;
  final Color bgColor;
  final VoidCallback onTap;
  final int badgeCount;

  const _QuickTile({
    required this.label,
    required this.icon,
    required this.iconColor,
    required this.bgColor,
    required this.onTap,
    this.badgeCount = 0,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: bgColor,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, color: iconColor, size: 22),
                ),
                const SizedBox(height: 8),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1A1A2E),
                    height: 1.25,
                  ),
                ),
              ],
            ),
            if (badgeCount > 0)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFD32F2F),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    badgeCount > 99 ? '99+' : '$badgeCount',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _EmptyStateCard extends StatelessWidget {
  final IconData icon;
  final String message;
  const _EmptyStateCard({required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Icon(icon, size: 40, color: Colors.grey[300]),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey[500]),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Recent Alerts card — shown at the bottom of MSWD's home screen only
// (see build() above). A direct port of the citizen app's home.dart
// _RecentAlertsCard: same 3-day cutoff, same 3-item cap, same row
// layout and "time ago" labels — "See all" just points at this app's
// own _DisasterAlertsScreen instead of the citizen app's AlertsScreen.
// ══════════════════════════════════════════════════════════════════

class _RecentAlertsCard extends StatefulWidget {
  const _RecentAlertsCard({super.key});

  @override
  State<_RecentAlertsCard> createState() => _RecentAlertsCardState();
}

class _RecentAlertsCardState extends State<_RecentAlertsCard> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _alerts = [];

  @override
  void initState() {
    super.initState();
    _loadAlerts();
  }

  Future<void> refresh({bool showSpinner = true}) =>
      _loadAlerts(showSpinner: showSpinner);

  /// The 3 newest alerts from the last 3 days, without the ones cleared on
  /// this phone (Disaster Alerts → swipe or Clear all).
  Future<void> _loadAlerts({bool showSpinner = true}) async {
    if (mounted && showSpinner) setState(() => _isLoading = true);

    final result = await ApiService.getAlerts();
    final cleared = await ClearedAlerts.ids();
    if (!mounted) return;

    setState(() {
      _isLoading = false;
      if (result.success && result.data is List) {
        final cutoff = DateTime.now().subtract(const Duration(days: 3));
        _alerts = (result.data as List)
            .map((e) => e as Map<String, dynamic>)
            .where((alert) {
              final id = int.tryParse('${alert['id'] ?? ''}');
              if (id != null && cleared.contains(id)) return false;
              final created = DateTime.tryParse(
                alert['created_at']?.toString() ?? '',
              );
              return created != null && created.isAfter(cutoff);
            })
            .take(3)
            .toList();
      }
    });
  }

  String _timeAgo(String? createdAt) {
    if (createdAt == null) return '';
    final date = DateTime.tryParse(createdAt);
    if (date == null) return '';
    final diff = DateTime.now().difference(date);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Recent Alerts',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1A1A2E),
                ),
              ),
              GestureDetector(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const _DisasterAlertsScreen(),
                  ),
                ).then((_) => _loadAlerts(showSpinner: false)),
                child: const Text(
                  'See all',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _gradientTop,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            )
          else if (_alerts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No alerts yet.',
                style: TextStyle(fontSize: 13, color: Colors.grey[500]),
              ),
            )
          else
            ..._alerts.map((alert) {
              final isAlertType = alert['type'] == 'Alerts';
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: isAlertType
                            ? const Color(0xFFFFEBEE)
                            : const Color(0xFFE3F2FD),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        isAlertType
                            ? Icons.warning_amber_rounded
                            : Icons.info_outline,
                        color: isAlertType
                            ? const Color(0xFFD32F2F)
                            : const Color(0xFF1565C0),
                        size: 17,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            alert['title'] ?? '',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              color: Color(0xFF1A1A2E),
                            ),
                          ),
                          if (alert['subtitle'] != null) ...[
                            const SizedBox(height: 1),
                            Text(
                              alert['subtitle'],
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey[600],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Text(
                      _timeAgo(alert['created_at']),
                      style: TextStyle(fontSize: 11, color: Colors.grey[400]),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Incident helpers (icon, colors, formatting) — shared across screens
// ══════════════════════════════════════════════════════════════════

IconData _incidentIcon(String? type) {
  switch (type) {
    case 'Fire':
      return Icons.local_fire_department_outlined;
    case 'Flood':
      return Icons.water_outlined;
    case 'Earthquake':
      return Icons.landscape_outlined;
    case 'Accident':
      return Icons.car_crash_outlined;
    case 'Medical Emergency':
      return Icons.medical_services_outlined;
    case 'Landslide':
      return Icons.terrain_outlined;
    case 'SOS Emergency':
      return Icons.emergency_outlined;
    default:
      return Icons.warning_amber_rounded;
  }
}

const Map<String, Color> _priorityColors = {
  'critical': Color(0xFFDC2626),
  'high': Color(0xFFF97316),
  'moderate': Color(0xFF10B981),
  'low': Color(0xFF3B82F6),
};

const Map<String, Color> _statusColors = {
  'pending': Color(0xFFF59E0B),
  'responding': Color(0xFF3B82F6),
  'acknowledged': Color(0xFF3B82F6),
  'for_review': Color(0xFF7C3AED),
  'resolved': Color(0xFF10B981),
};

String _statusLabel(String? status) {
  // Every incident sent to the app was approved by MDRRMO, so 'pending'
  // means no one has accepted it yet — the admin panel's "Active · Awaiting
  // Responder". It used to say "Pending", like a report waiting for
  // approval.
  if (status == null || status.isEmpty || status == 'pending') {
    return 'Awaiting Responder';
  }
  // The team's report is with MDRRMO. It isn't resolved yet: MDRRMO marks
  // it resolved when it approves the report (item 50 — it said "Under
  // Review").
  if (status == 'for_review') return 'For Review';
  return status[0].toUpperCase() + status.substring(1);
}

/// "Critical", "High", "Low" — empty when MDRRMO didn't set one.
String _priorityLabel(String? priority) {
  switch (priority) {
    case 'critical':
      return 'Critical';
    case 'high':
      return 'High';
    case 'moderate':
      return 'Moderate';
    case 'low':
      return 'Low';
    default:
      return '';
  }
}

/// "just now", "12 min ago", "3 hr ago", "2 days ago" — how long ago an API
/// timestamp was, by this phone's clock.
String _timeAgo(String? iso) {
  if (iso == null) return '';
  final at = DateTime.tryParse(iso);
  if (at == null) return '';
  final diff = DateTime.now().toUtc().difference(at.toUtc());
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} hr ago';
  return diff.inDays == 1 ? '1 day ago' : '${diff.inDays} days ago';
}

/// The response teams MDRRMO can send, in its order (Incident::TEAMS on the
/// server) — for Request Backup (item 55).
const Map<String, String> _responseTeams = {
  'BFP': 'Bureau of Fire Protection',
  'PNP': 'Philippine National Police',
  'SARS': 'Search and Rescue',
  'HCU': 'Health Care Unit',
};

/// The team codes in an API list (teams / sent_teams), in MDRRMO's order.
List<String> _teamCodes(dynamic raw) {
  final Set<String> picked = raw is List
      ? raw.map((e) => e.toString()).toSet()
      : <String>{};
  return _responseTeams.keys.where(picked.contains).toList();
}

/// "SARS", "SARS and HCU", "BFP, SARS and HCU".
String _joinTeams(List<String> teams) {
  if (teams.length <= 1) return teams.isEmpty ? '' : teams.first;
  return '${teams.sublist(0, teams.length - 1).join(', ')} and ${teams.last}';
}

/// "10:42 PM" — an API timestamp as Manila time, like [_formatDateTime].
String _clockTime(String? iso) {
  if (iso == null) return '';
  final utc = DateTime.tryParse(iso)?.toUtc();
  if (utc == null) return '';
  final manila = utc.add(const Duration(hours: 8));
  final hour12 = manila.hour % 12 == 0 ? 12 : manila.hour % 12;
  final minute = manila.minute.toString().padLeft(2, '0');
  return '$hour12:$minute ${manila.hour >= 12 ? 'PM' : 'AM'}';
}

const List<String> _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Formats a true UTC API timestamp ("...Z") as Manila (UTC+8)
/// wall-clock time by adding the fixed 8-hour offset directly, rather
/// than calling .toLocal() and trusting the device's own timezone
/// setting — same reasoning as the citizen app's alert.dart
/// (_formatManila): every ResQPulse responder is physically in
/// Rosales, Pangasinan, but a test device/emulator commonly defaults
/// its system clock to UTC, which .toLocal() would silently trust
/// instead and show times 8 hours off.
String _formatDateTime(String? iso) {
  if (iso == null) return '';
  final utc = DateTime.tryParse(iso)?.toUtc();
  if (utc == null) return '';
  final manila = utc.add(const Duration(hours: 8));
  final hour12 = manila.hour % 12 == 0 ? 12 : manila.hour % 12;
  final minute = manila.minute.toString().padLeft(2, '0');
  final period = manila.hour >= 12 ? 'PM' : 'AM';
  final month = _months[manila.month - 1];
  return '$hour12:$minute $period - $month ${manila.day}, ${manila.year}';
}

const List<String> _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// "Monday, Sep 14" — reuses the same [_months] table as
/// [_formatDateTime] above rather than a second copy.
String _todayLabel() {
  final now = DateTime.now();
  return '${_weekdays[now.weekday - 1]}, ${_months[now.month - 1]} ${now.day}';
}

/// Good morning/afternoon/evening by device clock — purely cosmetic, but
/// a static "Hello" never changes and starts feeling like dead chrome;
/// this at least reflects when the responder is actually opening the app.
String _greeting() {
  final hour = DateTime.now().hour;
  if (hour < 12) return 'Good morning';
  if (hour < 18) return 'Good afternoon';
  return 'Good evening';
}

const Map<String, IconData> _agencyIcons = {
  'PNP': Icons.local_police,
  'BFP': Icons.local_fire_department,
  'SARS': Icons.health_and_safety,
  'HCU': Icons.medical_services,
  'MSWD': Icons.volunteer_activism,
};

/// `photo_path` may be a JSON-encoded array string (new incidents) or a
/// single plain path (older rows) — handle both, same as the admin panel.
List<String> _photoPaths(dynamic photoPath) {
  if (photoPath == null) return [];
  if (photoPath is! String || photoPath.isEmpty) return [];
  try {
    final decoded = jsonDecode(photoPath);
    if (decoded is List) return decoded.map((e) => e.toString()).toList();
  } catch (_) {
    // Not JSON — treat as a single plain path.
  }
  return [photoPath];
}

String _photoUrl(String path) {
  final storageRoot = ApiService.baseUrl.endsWith('/api')
      ? ApiService.baseUrl.substring(0, ApiService.baseUrl.length - 4)
      : ApiService.baseUrl;
  return '$storageRoot/storage/$path';
}

/// Full-screen, pinch-to-zoom viewer for a tapped incident photo —
/// swipeable if there's more than one. Kept intentionally minimal (no
/// download/share) since this is just for a responder to size up the
/// scene before heading out.
void _openPhotoViewer(
  BuildContext context,
  List<String> photoPaths,
  int initialIndex,
) {
  showDialog(
    context: context,
    barrierColor: Colors.black,
    builder: (ctx) => Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          PageView.builder(
            controller: PageController(initialPage: initialIndex),
            itemCount: photoPaths.length,
            itemBuilder: (context, i) => InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: Image.network(
                  _photoUrl(photoPaths[i]),
                  fit: BoxFit.contain,
                  errorBuilder: (context, error, stack) => Icon(
                    Icons.broken_image_outlined,
                    color: Colors.grey[600],
                    size: 48,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 40,
            right: 16,
            child: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close, color: Colors.white, size: 28),
              onPressed: () => Navigator.pop(ctx),
            ),
          ),
        ],
      ),
    ),
  );
}

// ══════════════════════════════════════════════════════════════════
// Critical alert card — styled after the MDRRMO reference design
// ══════════════════════════════════════════════════════════════════

class _CriticalAlertCard extends StatelessWidget {
  final Map<String, dynamic> incident;
  final VoidCallback onViewDetails;

  const _CriticalAlertCard({
    required this.incident,
    required this.onViewDetails,
  });

  @override
  Widget build(BuildContext context) {
    // display_type ("SOS Alert — Accident", etc. — see Incident model's
    // getDisplayTypeAttribute()) is preferred over the raw emergency_type
    // so an SOS with a citizen-picked hazard type reads the same way here
    // as it does in the admin panel; an AI-detected type still wins when
    // present, since that's the model's own read on the photo.
    final String type =
        incident['ai_detected_type'] ??
        incident['display_type'] ??
        incident['emergency_type'] ??
        'Emergency';
    final String location = incident['location'] ?? 'Unknown location';
    final String time = _formatDateTime(incident['created_at']);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_critRedTop, _critRedBottom],
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: _critRedBottom.withOpacity(0.35),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.18),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  _incidentIcon(incident['emergency_type']),
                  color: Colors.white,
                  size: 30,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      type,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      location,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.9),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (time.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        time,
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.75),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: onViewDetails,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: _critRedBottom,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                ),
                elevation: 0,
              ),
              child: const Text(
                'View Details',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Generic incident-list screen — reused for Active Incidents & Critical
// ══════════════════════════════════════════════════════════════════

class _IncidentListScreen extends StatefulWidget {
  final String title;
  final String subtitle;
  final List<dynamic> incidents;
  final bool isLoading;
  final String? errorMessage;
  final Future<void> Function() onRetry;
  final IconData emptyIcon;
  final String emptyMessage;

  /// Optional: reads the list from Home again — the incidents, whether
  /// they're loading and the last error — every time [changes] fires (Home
  /// reloaded). Without it the screen showed only the copy it was opened
  /// with: opened while Home was loading it spun forever, and a mission
  /// you just accepted kept sitting in Active Incidents. Without [live]
  /// (Report History), the screen shows what its parent passes in.
  final IncidentFeed Function()? live;
  final Listenable? changes;

  /// Optional: the list under headings, in this order (Report History:
  /// For Review, then Resolved). Empty ones are left out.
  final List<_ListSection>? sections;

  const _IncidentListScreen({
    required this.title,
    required this.subtitle,
    required this.incidents,
    required this.isLoading,
    required this.errorMessage,
    required this.onRetry,
    required this.emptyIcon,
    required this.emptyMessage,
    this.live,
    this.changes,
    this.sections,
  });

  @override
  State<_IncidentListScreen> createState() => _IncidentListScreenState();
}

class _IncidentListScreenState extends State<_IncidentListScreen> {
  Future<void> _refresh() => widget.onRetry();

  @override
  Widget build(BuildContext context) {
    final changes = widget.changes;
    if (changes == null) return _buildList(context);
    return ListenableBuilder(
      listenable: changes,
      builder: (context, _) => _buildList(context),
    );
  }

  Widget _buildList(BuildContext context) {
    final IncidentFeed feed =
        widget.live?.call() ??
        (
          items: widget.incidents,
          isLoading: widget.isLoading,
          error: widget.errorMessage,
        );

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(
            Icons.arrow_back_ios_new,
            color: Color(0xFF1A1A2E),
            size: 20,
          ),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          widget.title,
          style: const TextStyle(
            color: Color(0xFF1A1A2E),
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        centerTitle: true,
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: _gradientTop,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Text(
              widget.subtitle,
              style: TextStyle(fontSize: 12.5, color: Colors.grey[600]),
            ),
            const SizedBox(height: 14),
            if (feed.isLoading && feed.items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (feed.error != null && feed.items.isEmpty)
              _EmptyStateCard(icon: Icons.error_outline, message: feed.error!)
            else if (feed.items.isEmpty)
              _EmptyStateCard(
                icon: widget.emptyIcon,
                message: widget.emptyMessage,
              )
            else if (widget.sections != null)
              ..._sectioned(context, feed.items, widget.sections!)
            else
              ...feed.items.map((incident) => _row(context, incident)),
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, dynamic incident) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _IncidentRowCard(
        incident: incident,
        // Refresh on the way back — the detail screen is where a mission
        // gets accepted, so the list must re-read the parent's data to
        // drop it.
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => _IncidentDetailScreen(incident: incident),
          ),
        ).then((_) => _refresh()),
      ),
    );
  }

  /// Each section's heading and cards, skipping empty sections; anything
  /// no section takes goes last, without a heading.
  List<Widget> _sectioned(
    BuildContext context,
    List<dynamic> items,
    List<_ListSection> sections,
  ) {
    final rows = <Widget>[];
    for (final section in sections) {
      final mine = items.where(section.test).toList();
      if (mine.isEmpty) continue;
      rows.add(
        _SectionHeading(
          section: section,
          count: mine.length,
          first: rows.isEmpty,
        ),
      );
      rows.addAll(mine.map((incident) => _row(context, incident)));
    }
    rows.addAll(
      items
          .where((i) => !sections.any((s) => s.test(i)))
          .map((incident) => _row(context, incident)),
    );
    return rows;
  }
}

/// A heading in an incident list and which incidents go under it.
class _ListSection {
  final String title;
  final String note;
  final Color color;
  final IconData icon;
  final bool Function(dynamic incident) test;

  const _ListSection({
    required this.title,
    required this.note,
    required this.color,
    required this.icon,
    required this.test,
  });
}

/// "⏳ FOR REVIEW  2" with what it means underneath.
class _SectionHeading extends StatelessWidget {
  final _ListSection section;
  final int count;
  final bool first;

  const _SectionHeading({
    required this.section,
    required this.count,
    required this.first,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: first ? 0 : 10, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(section.icon, size: 16, color: section.color),
              const SizedBox(width: 6),
              Text(
                section.title.toUpperCase(),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                  color: section.color,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: section.color.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: section.color,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            section.note,
            style: TextStyle(
              fontSize: 11.5,
              color: Colors.grey[600],
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class _IncidentRowCard extends StatelessWidget {
  final Map<String, dynamic> incident;
  final VoidCallback onTap;
  const _IncidentRowCard({required this.incident, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final String type = incident['emergency_type'] ?? 'Unknown';
    // "SOS Alert — Accident", etc. once the citizen picked a hazard type
    // on the SOS screen — see Incident::getDisplayTypeAttribute(). Only
    // used for the label shown; icon lookup and the SOS border/styling
    // below stay keyed on the raw `type` so they're unaffected.
    final String displayType = incident['display_type']?.toString() ?? type;
    final String? aiType = incident['ai_detected_type'];
    final String location = incident['location'] ?? '';
    final String status = (incident['status'] ?? 'pending').toString();
    // Report History: the team is done on scene (For Review or Resolved).
    final String teamLabel = status == 'for_review' || status == 'resolved'
        ? 'Responded'
        : 'Responding';
    final String? priority = incident['priority'];
    final bool isSos = type == 'SOS Emergency';
    final statusColor = _statusColors[status] ?? Colors.grey;
    // How urgent and how long ago, under the type: "Critical priority ·
    // 12 min ago". The priority used to show only as the icon's colour.
    final String priorityText = _priorityLabel(priority);
    final String ago = _timeAgo(incident['created_at']?.toString());
    final String? description = _textOrNull(incident['description']);
    final List<dynamic> respondersRaw = incident['responders'] is List
        ? incident['responders'] as List
        : const [];
    final List<Map<String, dynamic>> responders = respondersRaw
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    // Backup (item 55): MDRRMO sent your team as backup, or the latest
    // request from the team on it.
    final bool backupCall = incident['backup_call'] is Map;
    final List<dynamic> backups = incident['backup_requests'] is List
        ? incident['backup_requests'] as List
        : const [];
    final Map<dynamic, dynamic>? lastBackup =
        backups.isNotEmpty && backups.last is Map ? backups.last as Map : null;
    final bool activeHere = status == 'pending' || status == 'responding';
    final String? backupLine = !activeHere
        ? null
        : backupCall
        ? 'Backup needed — MDRRMO sent your team'
        : lastBackup?['status'] == 'waiting'
        ? 'Backup requested · waiting for MDRRMO'
        : lastBackup?['status'] == 'sent'
        ? 'Backup on the way: '
              '${_joinTeams(_teamCodes(lastBackup?['sent_teams']))}'
        : null;
    final Color backupColor = backupCall
        ? const Color(0xFFC2410C)
        : lastBackup?['status'] == 'sent'
        ? const Color(0xFF2E7D32)
        : const Color(0xFFB45309);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: isSos
              ? Border.all(color: const Color(0xFFFCA5A5), width: 1.5)
              : null,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.05),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color:
                    (priority != null
                            ? _priorityColors[priority] ?? _gradientTop
                            : _gradientTop)
                        .withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                _incidentIcon(type),
                color: priority != null
                    ? _priorityColors[priority] ?? _gradientTop
                    : _gradientTop,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          displayType,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                            color: Color(0xFF1A1A2E),
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: statusColor.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _statusLabel(status),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: statusColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      priorityText.isEmpty
                          ? 'No priority set'
                          : '$priorityText priority',
                      if (ago.isNotEmpty) ago,
                    ].join(' · '),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _priorityColors[priority] ?? Colors.grey[600],
                    ),
                  ),
                  if (aiType != null) ...[
                    const SizedBox(height: 3),
                    // Item 64: a guess, not a finding.
                    Text(
                      '✨ AI guess: $aiType',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF4338CA),
                      ),
                    ),
                  ],
                  if (location.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      location,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                    ),
                  ],
                  if (description != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                    ),
                  ],
                  if (responders.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        const Icon(
                          Icons.shield,
                          size: 12,
                          color: Color(0xFF2E7D32),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            responders.length == 1
                                ? '$teamLabel: ${responders.first['full_name'] ?? 'Assigned'}'
                                : '$teamLabel: ${responders.first['full_name'] ?? 'Assigned'} +${responders.length - 1} more',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF2E7D32),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (backupLine != null) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.group_add_rounded,
                          size: 13,
                          color: backupColor,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            backupLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: backupColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    _formatDateTime(incident['created_at']),
                    style: TextStyle(fontSize: 11, color: Colors.grey[400]),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: Colors.grey[400], size: 20),
          ],
        ),
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Report History — incidents THIS responder personally accepted (or
// backed up on) once the team sent its report: For Review while MDRRMO
// checks the report, Resolved once MDRRMO approves it (item 50: the two
// are under their own headings, so a report under review doesn't look
// resolved). Backed by its own endpoint
// (GET /responder/incidents/history, IncidentController::
// resolvedForResponder) rather than filtering the home screen's
// _incidents list, because that list only ever holds OPEN incidents —
// assignedToResponder() excludes resolved ones by design, so a resolved
// report disappears from it the moment it's closed out. This screen
// fetches its own data on open (and pull-to-refresh) instead of relying
// on anything the home screen already loaded.
// ══════════════════════════════════════════════════════════════════

class _ReportHistoryScreen extends StatefulWidget {
  const _ReportHistoryScreen();

  @override
  State<_ReportHistoryScreen> createState() => _ReportHistoryScreenState();
}

class _ReportHistoryScreenState extends State<_ReportHistoryScreen> {
  List<dynamic> _incidents = [];
  bool _isLoading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    final result = await ApiService.getResolvedIncidents();
    if (!mounted) return;
    setState(() {
      if (result.success) {
        _incidents = result.data as List<dynamic>;
      } else {
        _errorMessage = result.error;
      }
      _isLoading = false;
    });
  }

  /// Reports MDRRMO is still checking first — they aren't resolved yet —
  /// then the resolved ones.
  static final List<_ListSection> _sections = [
    _ListSection(
      title: 'For Review',
      note:
          'Your report is with MDRRMO. Not resolved yet — MDRRMO marks the '
          'incident resolved when they approve the report.',
      color: _statusColors['for_review']!,
      icon: Icons.hourglass_top_rounded,
      test: (i) => i['status'] == 'for_review',
    ),
    _ListSection(
      title: 'Resolved',
      note: 'MDRRMO approved the report.',
      color: _statusColors['resolved']!,
      icon: Icons.check_circle_outline,
      test: (i) => i['status'] == 'resolved',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return _IncidentListScreen(
      title: 'Report History',
      subtitle: 'Incidents you responded to, once your team sent the report.',
      incidents: _incidents,
      isLoading: _isLoading,
      errorMessage: _errorMessage,
      onRetry: _load,
      emptyIcon: Icons.fact_check_outlined,
      emptyMessage:
          'No reports yet. Incidents you\'ve responded to show up here once '
          'you send the Initial report.',
      sections: _sections,
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Disaster Alerts — same broadcast feed the citizen app reads from.
// This screen is now a direct port of the citizen app's alert.dart —
// same tabs (Recent alerts / Alert History), same 7-day recency
// window, same outlined-circle icon style, same keyword-matching
// logic. Previously this had its own separate, older implementation
// (flat list, no tabs, filled-circle icons) that had drifted out of
// sync with the citizen version.
// ══════════════════════════════════════════════════════════════════

/// Picks an icon + color that actually matches what the alert is about,
/// by keyword-matching the title/subtitle — the Alert model has no
/// hazard-category field (its `type` column is an audience switch:
/// Citizens/Responders/Both, not a hazard type), so this is the only
/// signal available. Falls back to a generic advisory icon rather than
/// mislabeling every alert as a flood.
class _AlertStyle {
  final IconData icon;
  final Color color;
  const _AlertStyle(this.icon, this.color);
}

const _defaultAlertStyle = _AlertStyle(Icons.campaign, Color(0xFF1A3A8F));

const Map<String, _AlertStyle> _alertKeywordStyles = {
  'fire': _AlertStyle(Icons.local_fire_department, Color(0xFFD32F2F)),
  'flood': _AlertStyle(Icons.water, Color(0xFF1565C0)),
  'typhoon': _AlertStyle(Icons.cyclone, Color(0xFF6A1B9A)),
  'storm': _AlertStyle(Icons.cyclone, Color(0xFF6A1B9A)),
  'earthquake': _AlertStyle(Icons.landscape, Color(0xFF6D4C41)),
  'landslide': _AlertStyle(Icons.terrain, Color(0xFF6D4C41)),
  'evacuat': _AlertStyle(
    Icons.directions_run,
    Color(0xFFE65100),
  ), // evacuate/evacuation
  'health': _AlertStyle(Icons.local_hospital, Color(0xFF00897B)),
  'power': _AlertStyle(Icons.bolt, Color(0xFFF9A825)),
  'water supply': _AlertStyle(Icons.water_drop, Color(0xFF1565C0)),
  'road': _AlertStyle(Icons.warning_amber_rounded, Color(0xFFE65100)),
};

_AlertStyle _styleForAlert(_AlertData alert) {
  final text = '${alert.title} ${alert.subtitle ?? ''}'.toLowerCase();
  for (final entry in _alertKeywordStyles.entries) {
    if (text.contains(entry.key)) return entry.value;
  }
  return _defaultAlertStyle;
}

/// Maps directly to the `alerts` table / Alert model fields —
/// same shape as the citizen app's _AlertData in alert.dart.
class _AlertData {
  /// The alert's id on the server — what "Clear" remembers on the phone.
  final int? id;
  final String title;
  final String? subtitle;
  final String? body;
  final String dateTime;
  final DateTime? createdAtUtc;
  final String type;

  const _AlertData({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.body,
    required this.dateTime,
    required this.createdAtUtc,
    required this.type,
  });

  factory _AlertData.fromJson(Map<String, dynamic> json) {
    // Same reasoning as the citizen app's alert.dart: keep this as a
    // true UTC instant (.toUtc(), not .toLocal()) and add a fixed
    // Manila (UTC+8) offset in _formatManila() below, instead of
    // trusting the device's own timezone setting — a test
    // device/emulator commonly defaults its system clock to UTC, even
    // though every ResQPulse responder is physically in Rosales,
    // Pangasinan.
    final createdAtUtc = DateTime.tryParse(
      json['created_at']?.toString() ?? '',
    )?.toUtc();

    return _AlertData(
      id: int.tryParse('${json['id'] ?? ''}'),
      title: json['title'] ?? '',
      subtitle: json['subtitle'],
      body: json['body'],
      dateTime: _formatManila(createdAtUtc),
      createdAtUtc: createdAtUtc,
      type: json['type'] ?? 'Alerts',
    );
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// Formats a true UTC instant as Manila (UTC+8) wall-clock time by
  /// adding the fixed 8-hour offset directly — see fromJson() above.
  static String _formatManila(DateTime? utc) {
    if (utc == null) return '';
    final manila = utc.add(const Duration(hours: 8));

    final month = _months[manila.month - 1];
    final hour12 = manila.hour % 12 == 0 ? 12 : manila.hour % 12;
    final minute = manila.minute.toString().padLeft(2, '0');
    final period = manila.hour >= 12 ? 'PM' : 'AM';

    return '$month ${manila.day}, ${manila.year} - $hour12:$minute $period';
  }
}

class _AlertCard extends StatelessWidget {
  final _AlertData alert;
  const _AlertCard({required this.alert});

  @override
  Widget build(BuildContext context) {
    final style = _styleForAlert(alert);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey[200]!, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: style.color, width: 2),
            ),
            child: Icon(style.icon, color: style.color, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  alert.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
                if (alert.subtitle != null && alert.subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    alert.subtitle!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey[600],
                    ),
                  ),
                ],
                if (alert.body != null && alert.body!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    alert.body!,
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: Color(0xFF1A1A2E),
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  alert.dateTime,
                  style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DisasterAlertsScreen extends StatefulWidget {
  const _DisasterAlertsScreen();

  @override
  State<_DisasterAlertsScreen> createState() => _DisasterAlertsScreenState();
}

/// Clearing past alerts (panel comment #22), the same as the residents'
/// app:
///  - by themselves: the server stops sending an alert when its time is up
///    (24 hours after it's sent — item 50) or when MDRRMO clears it;
///  - on this phone: swipe an alert away, or "Clear all" — with Undo. The
///    cleared ids are kept on the phone (ClearedAlerts).
class _DisasterAlertsScreenState extends State<_DisasterAlertsScreen> {
  String _selectedTab = 'Recent alerts';
  bool _isLoading = true;
  String? _errorMessage;

  final List<String> _tabs = ['Recent alerts', 'Alert History'];

  List<_AlertData> _allAlerts = [];

  /// Alerts cleared on this phone.
  Set<int> _cleared = {};

  @override
  void initState() {
    super.initState();
    _loadAlerts();
  }

  Future<void> _loadAlerts() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final result = await ApiService.getAlerts();
    final cleared = await ClearedAlerts.ids();

    if (!mounted) return;

    if (result.success && result.data is List) {
      final alerts = (result.data as List)
          .map((e) => _AlertData.fromJson(e as Map<String, dynamic>))
          .toList();
      // An alert the server no longer sends has cleared by itself.
      ClearedAlerts.keepOnly(alerts.map((a) => a.id).whereType<int>());
      setState(() {
        _allAlerts = alerts;
        _cleared = cleared;
        _isLoading = false;
      });
    } else {
      setState(() {
        _errorMessage = result.error ?? 'Could not load alerts.';
        _isLoading = false;
      });
    }
  }

  /// "Recent alerts" is an actual time cutoff (7 days), not just "the
  /// newest few regardless of age"; "Alert History" is every alert still
  /// showing, including whatever's in Recent too.
  List<_AlertData> _inTab(Iterable<_AlertData> alerts) {
    if (_selectedTab == 'Recent alerts') {
      final cutoff = DateTime.now().subtract(const Duration(days: 7));
      return alerts
          .where(
            (a) => a.createdAtUtc != null && a.createdAtUtc!.isAfter(cutoff),
          )
          .toList();
    }
    return alerts.toList();
  }

  bool _isCleared(_AlertData alert) =>
      alert.id != null && _cleared.contains(alert.id);

  /// This tab's alerts, minus the ones cleared on this phone.
  List<_AlertData> get _filtered =>
      _inTab(_allAlerts.where((a) => !_isCleared(a)));

  /// This tab had alerts, and all of them were cleared on this phone.
  bool get _allClearedHere =>
      _filtered.isEmpty && _inTab(_allAlerts).isNotEmpty;

  /// Hides alerts on this phone, with Undo.
  void _clear(List<_AlertData> alerts) {
    final ids = alerts.map((a) => a.id).whereType<int>().toList();
    if (ids.isEmpty) return;

    setState(() => _cleared = {..._cleared, ...ids});
    ClearedAlerts.clear(ids);

    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          ids.length == 1 ? 'Alert cleared' : '${ids.length} alerts cleared',
        ),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        action: SnackBarAction(label: 'UNDO', onPressed: () => _restore(ids)),
      ),
    );
  }

  void _restore(List<int> ids) {
    ClearedAlerts.restore(ids);
    if (!mounted) return;
    setState(() => _cleared = {..._cleared}..removeAll(ids));
  }

  Future<void> _confirmClearAll() async {
    final alerts = _filtered;
    if (alerts.isEmpty) return;

    final recent = _selectedTab == 'Recent alerts';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(recent ? 'Clear recent alerts?' : 'Clear all alerts?'),
        content: Text(
          '${alerts.length == 1 ? 'This alert' : 'These ${alerts.length} alerts'} '
          'will be removed from this phone. New alerts from MDRRMO will '
          'still show here.',
          style: const TextStyle(height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Clear all',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    if (ok == true && mounted) _clear(alerts);
  }

  /// Swipe left or right to clear an alert.
  Widget _alertItem(_AlertData alert) {
    final card = _AlertCard(alert: alert);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: alert.id == null
          ? card
          : Dismissible(
              key: ValueKey<int>(alert.id!),
              background: const _ClearBackground(alignStart: true),
              secondaryBackground: const _ClearBackground(alignStart: false),
              onDismissed: (_) => _clear([alert]),
              child: card,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final alerts = _filtered;
    final canClear = !_isLoading && _errorMessage == null && alerts.isNotEmpty;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(
            Icons.arrow_back_ios_new,
            color: Color(0xFF1A1A2E),
            size: 20,
          ),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text(
          'Disaster Alerts',
          style: TextStyle(
            color: Color(0xFF1A1A2E),
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        centerTitle: true,
        actions: [
          if (canClear)
            TextButton(
              onPressed: _confirmClearAll,
              child: const Text(
                'Clear all',
                style: TextStyle(
                  color: _gradientTop,
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Row(
              children: _tabs.map((tab) {
                final isSelected = _selectedTab == tab;
                return GestureDetector(
                  onTap: () => setState(() => _selectedTab = tab),
                  child: Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0xFF1A1A2E)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFF1A1A2E)
                            : Colors.grey[300]!,
                        width: 1.5,
                      ),
                    ),
                    child: Text(
                      tab,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isSelected ? Colors.white : Colors.grey[600],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    children: [
                      const SizedBox(height: 80),
                      Text(
                        _errorMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey[500], fontSize: 14),
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: TextButton(
                          onPressed: _loadAlerts,
                          child: const Text('Retry'),
                        ),
                      ),
                    ],
                  )
                : alerts.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    children: [
                      const SizedBox(height: 80),
                      Icon(
                        Icons.notifications_none_rounded,
                        size: 44,
                        color: Colors.grey[350],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _allClearedHere
                            ? 'You cleared these alerts. New alerts from MDRRMO will show here.'
                            : _selectedTab == 'Recent alerts'
                            ? 'No new alerts this week — check Alert History for past updates.'
                            : 'No alerts right now. Alerts from MDRRMO show here and clear by themselves after a while.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.grey[500],
                          fontSize: 15,
                          height: 1.4,
                        ),
                      ),
                      if (_allClearedHere) ...[
                        const SizedBox(height: 8),
                        Center(
                          child: TextButton(
                            onPressed: () => _restore(
                              _inTab(
                                _allAlerts,
                              ).map((a) => a.id).whereType<int>().toList(),
                            ),
                            child: const Text('Show them again'),
                          ),
                        ),
                      ],
                    ],
                  )
                : RefreshIndicator(
                    onRefresh: _loadAlerts,
                    color: _gradientTop,
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                      itemCount: alerts.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) return const _SwipeHint();
                        return _alertItem(alerts[index - 1]);
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// One line above the list, so people know an alert can be swiped away.
class _SwipeHint extends StatelessWidget {
  const _SwipeHint();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, left: 2),
      child: Row(
        children: [
          Icon(Icons.swipe, size: 15, color: Colors.grey[500]),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Swipe an alert to clear it. Old alerts clear by themselves.',
              style: TextStyle(fontSize: 12, color: Colors.grey[500]),
            ),
          ),
        ],
      ),
    );
  }
}

/// What shows behind an alert while it's swiped away.
class _ClearBackground extends StatelessWidget {
  final bool alignStart;
  const _ClearBackground({required this.alignStart});

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: alignStart ? Alignment.centerLeft : Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        color: const Color(0xFFE6E9F2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.done_all, color: _gradientTop, size: 20),
          SizedBox(width: 6),
          Text(
            'Clear',
            style: TextStyle(
              color: _gradientTop,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════
// Incident detail — interactive route map + info rows + Accept/Decline.
// Used from Critical Alert cards, Incident Locations, and every other
// incident list on the responder home screen.
//
// The map preview now uses IncidentRouteMap (flutter_map + a live route
// from the responder's current position to the incident) instead of a
// static image, and Accept Mission — after confirmation — launches the
// turn-by-turn NavigationScreen, passing the incident's id through so
// NavigationScreen's "Mark as Resolved" button can open
// IncidentResolutionScreen already knowing which incident it's for.
// ══════════════════════════════════════════════════════════════════

class _IncidentDetailScreen extends StatefulWidget {
  final Map<String, dynamic> incident;
  const _IncidentDetailScreen({required this.incident});

  @override
  State<_IncidentDetailScreen> createState() => _IncidentDetailScreenState();
}

class _IncidentDetailScreenState extends State<_IncidentDetailScreen> {
  // 'declined' reflects what THIS responder just did here (the server
  // keeps it and takes the incident off their list — see
  // Api\IncidentController::decline). Whether the mission has been
  // accepted, and by whom — including possibly several backup
  // responders — is read straight from incident['responders'], which
  // the backend now returns as a list once
  // /api/responder/incidents/{id}/accept has been called by anyone.
  String? _missionChoice; // null | 'accepted' | 'declined'
  bool _isSubmitting = false;

  // This device's own responder id — used only to tell "I've already
  // joined this incident" apart from "someone else has, but not me",
  // since backup support means both can be true for different people
  // looking at the same incident at the same time.
  String? _myResponderId;

  // This device's own agency — used only to recognize an MSWD account
  // (see _isMswd below). MSWD can still reach this screen from the
  // Incident Locations map (shown to them for situational awareness —
  // see responder_home.dart's isMswd), so this screen has to check for
  // itself rather than relying on never being opened by one.
  String? _myAgency;

  // Mutable local copy so a successful accept call can update who's
  // shown as "responding" immediately, without waiting on a full list
  // refresh from the home screen.
  late Map<String, dynamic> incident = Map<String, dynamic>.from(
    widget.incident,
  );

  @override
  void initState() {
    super.initState();
    _loadMyResponderId();
    // A push about an incident (e.g. MDRRMO answered a backup request, item
    // 55): show the latest here too.
    IncidentAlertService.incidentPushes.addListener(_refreshFromServer);
  }

  @override
  void dispose() {
    IncidentAlertService.incidentPushes.removeListener(_refreshFromServer);
    super.dispose();
  }

  /// Reads this incident again from the server (the same list Home uses).
  /// Leaves the screen as it is when it isn't in the list anymore (its
  /// report went to MDRRMO, or it was resolved) or there's no connection.
  Future<void> _refreshFromServer() async {
    final result = await ApiService.getAssignedIncidents();
    if (!mounted || !result.success || result.data is! List) return;
    for (final item in result.data as List) {
      if (item is Map && '${item['id']}' == '${incident['id']}') {
        setState(() => incident = Map<String, dynamic>.from(item));
        return;
      }
    }
  }

  Future<void> _loadMyResponderId() async {
    final me = await ApiService.getResponder();
    if (!mounted || me == null) return;
    setState(() {
      _myResponderId = me['id']?.toString();
      _myAgency = me['agency']?.toString();
    });
  }

  List<Map<String, dynamic>> get _responders {
    final raw = incident['responders'];
    if (raw is! List) return [];
    return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  bool get _hasResponders => _responders.isNotEmpty;

  /// Whether the responder currently looking at this screen is already
  /// on the incident — this, not [_hasResponders], is what should
  /// disable the Accept button. Other agencies/teams joining as backup
  /// shouldn't lock anyone else out.
  bool get _iHaveJoined =>
      _myResponderId != null &&
      _responders.any((r) => r['id']?.toString() == _myResponderId);

  /// MSWD manages evacuation centers, not incident response — see
  /// responder_home.dart's isMswd, which hides Active Incidents, Report
  /// History, Accepted Missions and Critical Alerts from their home
  /// screen entirely. Incident Locations is the one exception (kept for
  /// situational awareness), so this is the screen that has to draw the
  /// line instead: no Accept/Decline for MSWD, just the informational
  /// banner below. Api\IncidentController::accept() rejects an MSWD
  /// token regardless — this only keeps that account from tapping a
  /// button that can never succeed.
  bool get _isMswd => _myAgency == 'MSWD';

  /// Once an incident is resolved — by this responder, a teammate, or
  /// anyone else on it — there is nothing left to accept, decline, or
  /// resolve again. Without this check, a responder who had already
  /// joined kept seeing "START NAVIGATING"/"SUBMIT REPORT" for an
  /// incident that was already closed out (stale local `incident` copy,
  /// no live refresh), and could re-submit a resolve that the backend
  /// would only reject after the fact (see Api\IncidentController::
  /// resolve()'s 409 guard). Same status check the standalone
  /// incident_detail.dart screen already uses (`_isResolved`).
  bool get _isResolved => incident['status'] == 'resolved';

  /// The team's report is with MDRRMO (Incidents → For Review). It can't
  /// be changed unless MDRRMO sends it back.
  bool get _isUnderReview => incident['status'] == 'for_review';

  /// What MDRRMO asked the team to fix, while a report it sent back is
  /// waiting to be sent again (the report is Initial again by then).
  String? get _returnReason {
    final reason = (incident['report_return_reason'] ?? '').toString().trim();
    if (reason.isEmpty || incident['status'] != 'responding') return null;
    return _hasInitialReport ? reason : null;
  }

  /// The response team(s) MDRRMO sent this incident to when it verified
  /// it (Incident Details → Verify & Assign on the admin web). Only these
  /// teams see it and can accept it; MDRRMO can add a team later as
  /// backup. Empty for incidents approved before teams were assigned.
  List<String> get _assignedTeams {
    final raw = incident['assigned_teams'];
    if (raw is! List) return [];
    return raw
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  /// "BFP (your team) and SARS".
  String get _assignedTeamsLabel {
    final teams = _assignedTeams
        .map((t) => t == _myAgency ? '$t (your team)' : t)
        .toList();
    if (teams.length <= 1) return teams.isEmpty ? '' : teams.first;
    return '${teams.sublist(0, teams.length - 1).join(', ')} and ${teams.last}';
  }

  /// MDRRMO's instructions for the team, typed when it assigned the team.
  String? get _mdrrmoNotes {
    final notes = (incident['assignment_notes'] ?? '').toString().trim();
    return notes.isEmpty ? null : notes;
  }

  // ── Backup (item 55) ──────────────────────────────────────────────
  // The team on scene asks MDRRMO for backup (REQUEST BACKUP); MDRRMO
  // sends teams or says why it can't, and can send backup on its own.
  // The server sends every request with the incident (backup_requests,
  // oldest first), and, for a responder MDRRMO sent as backup who isn't
  // on it yet, backup_call.

  List<Map<String, dynamic>> get _backupRequests {
    final raw = incident['backup_requests'];
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// The latest backup request — its status is shown to the team on it.
  Map<String, dynamic>? get _latestBackup =>
      _backupRequests.isEmpty ? null : _backupRequests.last;

  /// MDRRMO hasn't answered the team's request yet (one at a time).
  bool get _backupWaiting =>
      _backupRequests.any((b) => b['status'] == 'waiting');

  /// MDRRMO sent this responder's team as backup: who's on scene, what's
  /// needed, when. Null when they're on it already.
  Map<String, dynamic>? get _backupCall {
    final raw = incident['backup_call'];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  /// Someone on the incident can ask for backup while it's being
  /// responded to.
  bool get _canRequestBackup =>
      _iHaveJoined &&
      !_isMswd &&
      !_isResolved &&
      !_isUnderReview &&
      incident['status'] == 'responding';

  /// The notes about this team's own part in the incident: MDRRMO sent the
  /// report back, a saved report that isn't sent yet, and the backup request
  /// with MDRRMO's answer. They show at the top, before the details, for the
  /// same responder the buttons at the bottom (START NAVIGATING, SUBMIT
  /// REPORT, REQUEST BACKUP) show for: one who has joined an incident that
  /// is still open.
  bool get _showTeamNotes =>
      _iHaveJoined && !_isMswd && !_isResolved && !_isUnderReview;

  /// REQUEST BACKUP: which team(s) and what's needed, sent to MDRRMO
  /// ([_BackupRequestSheet]).
  Future<void> _openBackupSheet() async {
    final int? incidentId = incident['id'] is int
        ? incident['id'] as int
        : int.tryParse('${incident['id']}');
    if (incidentId == null) return;

    final Map<String, dynamic>? result =
        await showModalBottomSheet<Map<String, dynamic>>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.white,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          ),
          builder: (_) =>
              _BackupRequestSheet(incidentId: incidentId, myAgency: _myAgency),
        );
    if (!mounted || result == null) return;

    if (result['incident'] is Map) {
      setState(
        () => incident = Map<String, dynamic>.from(result['incident'] as Map),
      );
    }
    final bool alreadyWaiting = result['already_waiting'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result['message']?.toString() ??
              'Backup requested. MDRRMO will send a team and let you know.',
        ),
        backgroundColor: alreadyWaiting
            ? Colors.orange[800]
            : const Color(0xFF2E7D32),
        duration: const Duration(seconds: 5),
      ),
    );
  }

  /// A report is saved on the incident but not with MDRRMO: one MDRRMO sent
  /// back, or an Initial report saved before the team could only send the
  /// Initial report (the incident was kept open then). The team sends it
  /// from the report form (IncidentResolutionScreen /
  /// Api\IncidentController::resolve()).
  bool get _hasInitialReport {
    final report = incident['report_data'];
    return report is Map && report['report_type'] == 'initial';
  }

  /// The team's report as sent, read-only, with the PDF MDRRMO sees
  /// (team_report.dart, item 48). The server gives it only to a responder
  /// on the incident.
  void _openTeamReport() {
    final int? id = incident['id'] is int
        ? incident['id'] as int
        : int.tryParse('${incident['id']}');
    if (id == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TeamReportScreen(
          incidentId: id,
          incidentLabel:
              incident['display_type']?.toString() ??
              incident['emergency_type']?.toString(),
        ),
      ),
    );
  }

  /// "VIEW REPORT", once the report can't be changed here anymore.
  Widget _viewReportButton(Color color) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: OutlinedButton.icon(
        onPressed: _openTeamReport,
        icon: const Icon(Icons.description_outlined, size: 20),
        label: const Text(
          'VIEW REPORT',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.6,
          ),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: color,
          side: BorderSide(color: color, width: 1.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
          ),
        ),
      ),
    );
  }

  /// Opens the report form. Sending the report goes straight back to Home
  /// — it's with MDRRMO then (Report History → For Review).
  Future<void> _openReport() async {
    final updated = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute<Map<String, dynamic>>(
        builder: (_) => IncidentResolutionScreen(
          incidentId: incident['id'] is int
              ? incident['id'] as int
              : int.tryParse('${incident['id']}'),
          incidentLabel: incident['emergency_type']?.toString(),
        ),
      ),
    );
    if (!mounted || updated == null) return;
    setState(() => incident = {...incident, ...updated});
  }

  /// "SUBMIT REPORT", or "UPDATE & SEND REPORT" when one is saved on the
  /// incident (sent back by MDRRMO, or saved before).
  Widget _reportButton() {
    final bool updating = _hasInitialReport;
    const Color green = Color(0xFF2E9E4F);
    const Color amber = Color(0xFFB45309);
    final Color color = updating ? amber : green;

    return SizedBox(
      width: double.infinity,
      height: 52,
      child: OutlinedButton.icon(
        onPressed: _openReport,
        // A send icon, not a check: sending the report doesn't resolve the
        // incident — MDRRMO does, when it approves the report (item 50).
        icon: Icon(updating ? Icons.edit_note : Icons.send_outlined, size: 20),
        label: Text(
          updating ? 'UPDATE & SEND REPORT' : 'SUBMIT REPORT',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.6,
          ),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: color,
          side: BorderSide(color: color, width: 1.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
          ),
        ),
      ),
    );
  }

  /// Orange note at the top when MDRRMO sent the report back.
  Widget _returnedNote(String reason) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3E0),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFB8C00)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.assignment_return_outlined,
            color: Color(0xFFE65100),
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  const TextSpan(
                    text: 'MDRRMO sent your report back: ',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  TextSpan(text: reason),
                  const TextSpan(
                    text: '\nFix it, then send it to MDRRMO again.',
                  ),
                ],
              ),
              style: const TextStyle(
                fontSize: 12.5,
                color: Color(0xFF5D4037),
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Blue box near the top: MDRRMO's instructions for the team.
  Widget _mdrrmoNote(String notes) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFE3F2FD),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF90CAF9)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.campaign_outlined,
            color: Color(0xFF1565C0),
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Instructions from MDRRMO',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF1565C0),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  notes,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1A1A2E),
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Small amber note at the top while a saved report hasn't been sent to
  /// MDRRMO.
  Widget _initialReportNote(String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFFB300)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.edit_note, color: Color(0xFFB45309), size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 12.5,
                color: Color(0xFF5D4037),
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The latest backup request and MDRRMO's answer, for the team on it
  /// (item 55): waiting, on the way, or can't send. Shown at the top, before
  /// the details.
  Widget _backupStatus(Map<String, dynamic> backup) {
    final String status = (backup['status'] ?? '').toString();
    final List<String> asked = _teamCodes(backup['teams']);
    final List<String> sent = _teamCodes(backup['sent_teams']);
    final String? needs = _textOrNull(backup['needs']);
    final String? reply = _textOrNull(backup['reply']);
    final String? askedBy = _textOrNull(backup['requested_by']);
    final String askedAt = _clockTime(backup['created_at']?.toString());
    final String answeredAt = _clockTime(backup['handled_at']?.toString());

    final Color background;
    final Color border;
    final Color ink;
    final IconData icon;
    final String title;
    final List<String> lines;
    if (status == 'sent') {
      background = const Color(0xFFE8F5E9);
      border = const Color(0xFF81C784);
      ink = const Color(0xFF1B5E20);
      icon = Icons.group_add_rounded;
      title = 'Backup on the way — ${_joinTeams(sent)}';
      lines = [
        'MDRRMO sent them${answeredAt.isEmpty ? '' : ' at $answeredAt'}. '
            'They show in the team list when they join.',
        if (needs != null) 'Needed: $needs',
      ];
    } else if (status == 'declined') {
      background = const Color(0xFFFFEBEE);
      border = const Color(0xFFEF9A9A);
      ink = const Color(0xFFB71C1C);
      icon = Icons.info_outline_rounded;
      title = "MDRRMO can't send backup right now";
      lines = [
        reply ?? 'Call MDRRMO for help.',
        'You asked for ${_joinTeams(asked)}'
            '${answeredAt.isEmpty ? '' : ' · answered $answeredAt'}.',
      ];
    } else {
      background = const Color(0xFFFFF7ED);
      border = const Color(0xFFFDBA74);
      ink = const Color(0xFF9A3412);
      icon = Icons.hourglass_top_rounded;
      title = 'Backup requested — waiting for MDRRMO';
      lines = [
        '${askedBy ?? 'Your team'} asked for ${_joinTeams(asked)}'
            '${askedAt.isEmpty ? '' : ' at $askedAt'}.',
        if (needs != null) '“$needs”',
      ];
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: ink, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.bold,
                    color: ink,
                  ),
                ),
                for (final line in lines) ...[
                  const SizedBox(height: 3),
                  Text(
                    line,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF3E2723),
                      height: 1.35,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// At the top, for a team MDRRMO sent as backup that isn't on it yet
  /// (item 55): who's on scene and what's needed. JOIN AS BACKUP is below.
  Widget _backupCallBanner(Map<String, dynamic> call) {
    final String? lead = _textOrNull(call['lead']);
    final String? needs = _textOrNull(call['needs']);
    final String sentAt = _clockTime(call['sent_at']?.toString());

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFEA580C), width: 1.4),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.group_add_rounded,
            color: Color(0xFFEA580C),
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'MDRRMO needs your team as backup',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFC2410C),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${lead ?? 'A team'} is on scene.'
                  '${sentAt.isEmpty ? '' : ' Sent $sentAt.'}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF3E2723),
                    height: 1.35,
                  ),
                ),
                if (needs != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    'Needed: $needs',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A2E),
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 3),
                Text(
                  'Tap JOIN AS BACKUP below to go.',
                  style: TextStyle(fontSize: 12, color: Colors.grey[700]),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// REQUEST BACKUP — for the team on it (item 55).
  Widget _requestBackupButton({required bool again}) {
    const Color orange = Color(0xFFEA580C);
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: OutlinedButton.icon(
        onPressed: _openBackupSheet,
        icon: const Icon(Icons.group_add_outlined, size: 20),
        label: Text(
          again ? 'REQUEST MORE BACKUP' : 'REQUEST BACKUP',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.6,
          ),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: orange,
          side: const BorderSide(color: orange, width: 1.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
          ),
        ),
      ),
    );
  }

  /// The resident who reported it, when they have an account.
  Map<String, dynamic>? get _citizen => incident['citizen'] is Map
      ? Map<String, dynamic>.from(incident['citizen'] as Map)
      : null;

  // A guest has no account, but types a name and number before sending
  // (guest_name / guest_mobile). Guest reports and SOS used to show "Not
  // available" here even though MDRRMO has both.
  String get _reporterName =>
      _textOrNull(_citizen?['full_name']) ??
      _textOrNull(incident['guest_name']) ??
      'Name not given';

  String? get _reporterMobile =>
      _textOrNull(_citizen?['mobile']) ?? _textOrNull(incident['guest_mobile']);

  /// "Resident · verified account", "Guest — no account"…
  String get _reporterKind {
    final citizen = _citizen;
    if (citizen != null) {
      switch (citizen['verification_status']) {
        case 'verified':
          return 'Resident · verified account';
        case 'rejected':
          return 'Resident · their ID was rejected';
        default:
          return 'Resident · account not verified yet';
      }
    }
    return incident['citizen_id'] != null ? 'Resident' : 'Guest — no account';
  }

  bool get _hasCoords =>
      incident['latitude'] != null && incident['longitude'] != null;

  /// "15.90500, 120.64500".
  String get _coordsText =>
      '${_lat.toStringAsFixed(5)}, ${_lng.toStringAsFixed(5)}';

  /// What the reporter typed in Report Emergency's Landmark box, e.g.
  /// "Beside the chapel, blue gate" (item 59).
  String? get _landmark => _textOrNull(incident['landmark']);

  /// How close the reporter's GPS pin is, in meters, as their phone said.
  /// Null from older apps.
  int? get _gpsAccuracy {
    final value = incident['location_accuracy'];
    final meters = value is num
        ? value.round()
        : int.tryParse('${value ?? ''}');
    return (meters != null && meters > 0) ? meters : null;
  }

  /// The pin may be off by more than 100 m.
  bool get _gpsApproximate => (_gpsAccuracy ?? 0) > 100;

  /// How many minutes before the report the phone got its pin, when it had
  /// to send an older one — 2 or more, else null.
  int? get _gpsAgeMinutes {
    final fixed = DateTime.tryParse('${incident['location_fixed_at'] ?? ''}');
    final created = DateTime.tryParse('${incident['created_at'] ?? ''}');
    if (fixed == null || created == null) return null;
    final minutes = created.difference(fixed).inMinutes;
    return minutes >= 2 ? minutes : null;
  }

  /// Under the GPS pin: how close it is, and what to do when it's rough or
  /// old (item 59).
  String get _gpsNote {
    final lines = <String>[];
    final meters = _gpsAccuracy;
    if (meters != null) {
      lines.add(
        _gpsApproximate
            ? 'Approximate — within about ${_distanceText(meters)}. Call the '
                  'reporter for the exact spot.'
            : 'Within about ${_distanceText(meters)}.',
      );
    }
    final age = _gpsAgeMinutes;
    if (age != null) {
      lines.add(
        'From ${_minutesText(age)} before the report — the phone couldn\'t '
        'get a new one.',
      );
    }
    lines.add('Tap to copy');
    return lines.join('\n');
  }

  /// Where it stands: Awaiting Responder, Responding, For Review (the
  /// team's report is with MDRRMO — not resolved yet), Resolved.
  String get _stageText {
    if (_isResolved) return 'Resolved';
    if (_isUnderReview) return 'For Review';
    if (_hasResponders) {
      return _responders.length == 1
          ? 'Responding'
          : '${_responders.length} Responding';
    }
    return 'Awaiting Responder';
  }

  Color get _stageColor =>
      _statusColors[_isResolved
          ? 'resolved'
          : _isUnderReview
          ? 'for_review'
          : _hasResponders
          ? 'responding'
          : 'pending'] ??
      Colors.grey;

  /// The team's MDRRMC report in one line: what kind, and where it is.
  /// Since item 49 the team sends only the Initial report; a Final one is
  /// from before that.
  String? get _reportLine {
    final report = incident['report_data'];
    final String kind = report is Map && report['report_type'] == 'final'
        ? 'Final report'
        : 'Initial report';
    if (_isUnderReview) {
      final at = _formatDateTime(incident['report_submitted_at']?.toString());
      return at.isEmpty
          ? '$kind sent · For Review with MDRRMO'
          : '$kind sent $at · For Review with MDRRMO';
    }
    if (report is! Map) return null;
    if (_returnReason != null) {
      return 'Sent back by MDRRMO · fix it and send it again';
    }
    if (_isResolved) {
      return report['edited_by'] != null
          ? '$kind · approved by MDRRMO, with corrections'
          : '$kind · approved by MDRRMO';
    }
    final at = _formatDateTime(report['updated_at']?.toString());
    if (report['report_type'] == 'initial') {
      return at.isEmpty
          ? 'Initial report · saved, not sent to MDRRMO yet'
          : 'Initial report · saved $at, not sent to MDRRMO yet';
    }
    return at.isEmpty ? 'Final report' : 'Final report · sent $at';
  }

  /// What the team on scene wrote in their report — the situation, how
  /// many people were hurt, what was done — so a team joining as backup
  /// knows it too. Casualties are counted; their names stay in the report.
  List<Widget> _reportDetails() {
    final report = incident['report_data'];
    if (report is! Map) return const [];
    final String? narrative = _textOrNull(report['narrative']);
    final String? effects = _textOrNull(report['effects']);
    final String? actions = _textOrNull(report['actions_taken']);
    final casualties = report['casualties'];
    int count(String key) => casualties is Map && casualties[key] is List
        ? (casualties[key] as List).length
        : 0;
    final int dead = count('dead');
    final int injured = count('injured');
    final int missing = count('missing');

    return [
      if (narrative != null)
        _InfoRow(
          icon: Icons.article_outlined,
          label: 'What they found',
          value: narrative,
          plainValue: true,
        ),
      _InfoRow(
        icon: Icons.personal_injury_outlined,
        label: 'Casualties',
        value: dead + injured + missing == 0
            ? 'None reported'
            : '$dead dead · $injured injured · $missing missing',
      ),
      if (effects != null)
        _InfoRow(
          icon: Icons.home_repair_service_outlined,
          label: 'Effects',
          value: effects,
          plainValue: true,
        ),
      if (actions != null)
        _InfoRow(
          icon: Icons.handyman_outlined,
          label: 'Actions taken',
          value: actions,
          plainValue: true,
        ),
    ];
  }

  /// When a responder accepted, as the server saved it — only used to put
  /// the first one (the lead) first. Missing ones go last.
  String _acceptedAt(Map<String, dynamic> responder) {
    final pivot = responder['pivot'];
    return (pivot is Map ? pivot['accepted_at'] : null)?.toString() ?? '~';
  }

  /// Who's on it: the first to accept (the lead), then backup — each with
  /// their team and badge, and a call button for the others.
  Widget _teamList() {
    if (!_hasResponders) {
      return const _InfoRow(
        icon: Icons.shield_outlined,
        label: 'Responding team',
        value: 'No one has accepted yet',
      );
    }
    final team = [..._responders]
      ..sort((a, b) => _acceptedAt(a).compareTo(_acceptedAt(b)));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.shield_outlined, color: Colors.grey[500], size: 22),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                team.length == 1
                    ? 'Responding team'
                    : 'Responding teams (${team.length})',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Colors.grey[500],
                  fontWeight: FontWeight.w500,
                ),
              ),
              for (var i = 0; i < team.length; i++)
                _teamMember(team[i], lead: i == 0),
            ],
          ),
        ),
      ],
    );
  }

  Widget _teamMember(Map<String, dynamic> r, {required bool lead}) {
    final bool isMe =
        _myResponderId != null && r['id']?.toString() == _myResponderId;
    final String? mobile = _textOrNull(r['mobile']);
    final String? agency = _textOrNull(r['agency']);
    final String? badge = _textOrNull(r['badge_number']);
    final String? station = _textOrNull(r['unit_station']);
    final String details = [
      lead ? 'Lead' : 'Backup',
      if (agency != null) agency,
      if (badge != null) 'Badge $badge',
      if (station != null) station,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_textOrNull(r['full_name']) ?? 'Responder'}'
                  '${isMe ? ' (You)' : ''}',
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF1A1A2E),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  details,
                  style: TextStyle(fontSize: 12.5, color: Colors.grey[600]),
                ),
              ],
            ),
          ),
          if (mobile != null && !isMe)
            _RoundAction(
              icon: Icons.call,
              color: const Color(0xFF2E7D32),
              tooltip: 'Call $mobile',
              onTap: () =>
                  _callNumber(mobile, r['full_name']?.toString() ?? 'them'),
            ),
        ],
      ),
    );
  }

  /// The reporter's photos side by side; tap one to see it full screen.
  Widget _photoStrip(List<String> photoPaths) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.photo_library_outlined, color: Colors.grey[500], size: 22),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                photoPaths.length == 1
                    ? 'Photo from the reporter'
                    : '${photoPaths.length} photos from the reporter',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Colors.grey[500],
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 92,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: photoPaths.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, i) => GestureDetector(
                    onTap: () => _openPhotoViewer(context, photoPaths, i),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.network(
                        _photoUrl(photoPaths[i]),
                        width: 92,
                        height: 92,
                        fit: BoxFit.cover,
                        loadingBuilder: (context, child, progress) {
                          if (progress == null) return child;
                          return Container(
                            width: 92,
                            height: 92,
                            color: const Color(0xFFF0F0F0),
                            child: const Center(
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                          );
                        },
                        errorBuilder: (context, error, stack) => Container(
                          width: 92,
                          height: 92,
                          color: const Color(0xFFF0F0F0),
                          child: Icon(
                            Icons.broken_image_outlined,
                            color: Colors.grey[400],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  double get _lat =>
      double.tryParse('${incident['latitude'] ?? ''}') ?? 15.8952;
  double get _lng =>
      double.tryParse('${incident['longitude'] ?? ''}') ?? 120.6263;

  Future<void> _handleAccept() async {
    // MSWD doesn't respond to incidents. The button is hidden in this
    // case too (see build() below) — this only guards a stale tap
    // racing the rebuild, since Api\IncidentController::accept()
    // rejects an MSWD token regardless.
    if (_isMswd) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'MSWD accounts manage evacuation centers, not incident response.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    // Already resolved — nothing to accept. The button is hidden in
    // this case too, but this guards against a stale tap racing the
    // rebuild (e.g. another responder resolved it moments earlier).
    if (_isResolved) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('This incident has already been resolved.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    // Already joined by THIS responder — nothing to confirm, just say
    // so. The Accept button is disabled in this case too, but this
    // guards against a stale tap racing the rebuild.
    if (_iHaveJoined) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You\'re already responding to this incident.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final bool isBackup = _hasResponders;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          isBackup ? 'Join as backup support?' : 'Accept this mission?',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        content: Text(
          isBackup
              ? '${_responders.length} team${_responders.length == 1 ? ' is' : 's are'} '
                    'already responding. You\'ll be added as backup support and '
                    'taken straight to turn-by-turn navigation.'
              : 'You\'ll be marked as responding to this incident, and taken '
                    'straight to turn-by-turn navigation.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Colors.grey[600])),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2E7D32),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Accept', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final incidentId = incident['id'] is int
        ? incident['id'] as int
        : int.tryParse('${incident['id']}');

    if (incidentId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('This incident has no valid ID — cannot accept.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);

    final result = await ApiService.acceptIncident(incidentId);

    if (!mounted) return;
    setState(() => _isSubmitting = false);

    if (!result.success) {
      // A 409 here (incident already resolved, or some other genuine
      // failure) still carries the up-to-date `incident` when the
      // backend sends one — pick it up so this screen's buttons reflect
      // reality (e.g. switch to the resolved state) instead of staying
      // stale and inviting another failed tap.
      final data = result.data;
      if (data is Map && data['incident'] is Map) {
        setState(
          () => incident = Map<String, dynamic>.from(data['incident'] as Map),
        );
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.error ?? 'Could not accept this mission.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    // Success — pick up the server's copy (now includes the full
    // `responders` list and status: 'responding') so the UI reflects
    // the real, persisted state.
    final data = result.data;
    if (data is Map && data['incident'] is Map) {
      incident = Map<String, dynamic>.from(data['incident'] as Map);
    }
    setState(() => _missionChoice = 'accepted');

    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NavigationScreen(
          destinationLat: _lat,
          destinationLng: _lng,
          destinationLabel: incident['location']?.toString() ?? 'Incident',
          incidentId: incidentId,
        ),
      ),
    );
  }

  Future<void> _handleDecline() async {
    if (_isMswd || _iHaveJoined || _isResolved) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text(
          'Decline this mission?',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        content: const Text(
          'Other available responders in your agency will still see this '
          'incident.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: Colors.grey[600])),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Decline', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isSubmitting = true);

    final incidentId = incident['id'] is int
        ? incident['id'] as int
        : int.tryParse('${incident['id']}');
    // The server keeps the decline: the incident leaves this account's list
    // (MDRRMO sees who declined, and can send it again). So a decline that
    // didn't reach the server isn't one — it used to say "Mission
    // declined." even then, and the incident stayed in the list.
    final result = incidentId == null
        ? null
        : await ApiService.declineIncident(incidentId);

    if (!mounted) return;
    if (result == null || !result.success) {
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result?.error ?? 'Could not decline this mission. Try again.',
          ),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    setState(() {
      _isSubmitting = false;
      _missionChoice = 'declined';
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Mission declined.')));
  }

  /// Calls the reporter, or another responder on the incident.
  Future<void> _callNumber(String number, String who) async {
    final opened = await openDialer(number);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Couldn\'t open the phone app. Dial $number to reach $who.',
          ),
        ),
      );
    }
  }

  void _copyCoords() {
    Clipboard.setData(ClipboardData(text: _coordsText));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('GPS pin copied: $_coordsText')));
  }

  /// Copies what the team needs to know, to paste in a message: what, how
  /// urgent, where (with a map link), when, and MDRRMO's instructions. The
  /// reporter's name and number stay out of it.
  void _handleShare() {
    final type =
        incident['display_type'] ?? incident['emergency_type'] ?? 'Incident';
    final String priority = _priorityLabel(incident['priority']?.toString());
    final lines = <String>[
      '$type${priority.isEmpty ? '' : ' — $priority priority'}',
      (incident['location'] ?? 'Unknown location').toString(),
      if (_landmark != null) 'Landmark: $_landmark',
      if (_hasCoords)
        'GPS: $_coordsText (https://maps.google.com/?q=$_lat,$_lng)'
            '${_gpsApproximate ? ' — approximate, within about ${_distanceText(_gpsAccuracy!)}' : ''}',
      'Reported: ${_formatDateTime(incident['created_at']?.toString())}',
      if (_mdrrmoNotes != null) 'MDRRMO: $_mdrrmoNotes',
    ];
    Clipboard.setData(ClipboardData(text: lines.join('\n')));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Incident details copied — paste them in a message.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final String rawType = incident['emergency_type'] ?? 'Unknown';
    // Title text uses display_type ("SOS Alert — Accident") when
    // available; the icon lookup just below stays keyed on rawType.
    final String type = incident['display_type']?.toString() ?? rawType;
    final String location = _textOrNull(incident['location']) ?? '—';
    final String? priority = incident['priority'];
    final String priorityText = _priorityLabel(priority);
    final String? reporterMobile = _reporterMobile;
    final String reportedAgo = _timeAgo(incident['created_at']?.toString());
    final String reportedAt = _formatDateTime(
      incident['created_at']?.toString(),
    );
    final String approvedAt = _formatDateTime(
      incident['reviewed_at']?.toString(),
    );
    final String? description = _textOrNull(incident['description']);
    final String? aiType = _textOrNull(incident['ai_detected_type']);
    final String? aiConfidence = _textOrNull(incident['ai_confidence']);
    final String? aiAnalysis = _textOrNull(incident['ai_analysis']);

    final List<String> photoPaths = _photoPaths(incident['photo_path']);

    final iconColor = priority != null
        ? (_priorityColors[priority] ?? const Color(0xFFDC2626))
        : const Color(0xFFDC2626);

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(
            Icons.arrow_back_ios_new,
            color: Color(0xFF1A1A2E),
            size: 20,
          ),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text(
          'Incident Details',
          style: TextStyle(
            color: Color(0xFF1A1A2E),
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'Copy for a message',
            icon: const Icon(
              Icons.ios_share_rounded,
              color: Color(0xFF1A1A2E),
              size: 20,
            ),
            onPressed: _handleShare,
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          // ── Map preview — this incident's location only, plus a live
          // route from the responder's current position ──
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: _hasCoords
                ? IncidentRouteMap(
                    incidentLat: _lat,
                    incidentLng: _lng,
                    incidentLabel: location,
                    height: 200,
                  )
                : Container(
                    height: 180,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8EDF5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: Icon(
                        Icons.map_outlined,
                        color: Colors.grey[400],
                        size: 40,
                      ),
                    ),
                  ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // ── What it is, how urgent, where it stands ──
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: iconColor,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _incidentIcon(rawType),
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            type,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1A1A2E),
                              height: 1.25,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _DetailChip(
                                label: priorityText.isEmpty
                                    ? 'No priority set'
                                    : '$priorityText priority',
                                color: priorityText.isEmpty
                                    ? Colors.grey
                                    : iconColor,
                                filled: priorityText.isNotEmpty,
                              ),
                              _DetailChip(
                                label: _missionChoice == 'declined'
                                    ? 'You declined'
                                    : _stageText,
                                color: _missionChoice == 'declined'
                                    ? const Color(0xFFDC2626)
                                    : _stageColor,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 16,
                      color: Colors.grey[500],
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        [
                          if (reportedAgo.isNotEmpty) 'Reported $reportedAgo',
                          if (reportedAt.isNotEmpty) reportedAt,
                          // Kept on one line when the text wraps.
                          if (incident['id'] != null)
                            'Incident\u00A0#${incident['id']}',
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey[700],
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (_mdrrmoNotes != null) ...[
                  _mdrrmoNote(_mdrrmoNotes!),
                  const SizedBox(height: 16),
                ],
                // MDRRMO sent this team as backup (item 55).
                if (_backupCall != null &&
                    !_iHaveJoined &&
                    !_isMswd &&
                    !_isResolved &&
                    !_isUnderReview) ...[
                  _backupCallBanner(_backupCall!),
                  const SizedBox(height: 16),
                ],
                // The team's own notes come before the details below, with the
                // ones above: MDRRMO sent the report back, a saved report that
                // isn't sent yet, and the backup request with MDRRMO's answer
                // (item 55). The buttons they go with stay at the bottom.
                if (_showTeamNotes) ...[
                  if (_returnReason != null) ...[
                    _returnedNote(_returnReason!),
                    const SizedBox(height: 16),
                  ] else if (_hasInitialReport) ...[
                    _initialReportNote(
                      'Your Initial report is saved but not sent to MDRRMO '
                      'yet. Send it with UPDATE & SEND REPORT — MDRRMO '
                      'reviews it, then closes the incident.',
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (_latestBackup != null) ...[
                    _backupStatus(_latestBackup!),
                    const SizedBox(height: 16),
                  ],
                ],

                // ── Where ──
                _DetailSection(
                  title: 'Location',
                  children: [
                    _InfoRow(
                      icon: Icons.location_on_outlined,
                      label: 'Address',
                      value: location,
                    ),
                    if (_landmark != null)
                      _InfoRow(
                        icon: Icons.signpost_outlined,
                        label: 'Landmark',
                        value: _landmark!,
                        note: 'From the reporter',
                      ),
                    if (_hasCoords)
                      _InfoRow(
                        icon: Icons.my_location_rounded,
                        label: 'GPS pin',
                        value: _coordsText,
                        note: _gpsNote,
                        noteColor: (_gpsApproximate || _gpsAgeMinutes != null)
                            ? const Color(0xFFB45309)
                            : null,
                        onTap: _copyCoords,
                        actionIcon: Icons.copy_rounded,
                        actionColor: const Color(0xFF1565C0),
                      )
                    else
                      const _InfoRow(
                        icon: Icons.location_off_outlined,
                        label: 'GPS pin',
                        value: 'Not sent',
                        note: 'Call the reporter for the exact spot.',
                      ),
                  ],
                ),

                // ── Who reported it ──
                _DetailSection(
                  title: 'Reporter',
                  children: [
                    _InfoRow(
                      icon: Icons.person_outline_rounded,
                      label: 'Reported by',
                      value: _reporterName,
                      note: _reporterKind,
                    ),
                    _InfoRow(
                      icon: Icons.phone_outlined,
                      label: 'Contact number',
                      value: reporterMobile ?? 'Not given',
                      // Tap to call the reporter, e.g. to find the exact spot.
                      onTap: reporterMobile == null
                          ? null
                          : () => _callNumber(reporterMobile, 'the reporter'),
                    ),
                  ],
                ),

                // ── What happened ──
                _DetailSection(
                  title: 'What happened',
                  children: [
                    _InfoRow(
                      icon: Icons.notes_rounded,
                      label: 'Description',
                      value: description ?? 'No description given.',
                      plainValue: true,
                    ),
                    if (photoPaths.isNotEmpty) _photoStrip(photoPaths),
                    if (aiType != null)
                      _InfoRow(
                        icon: Icons.auto_awesome,
                        label: 'AI photo check',
                        value:
                            'Looks like $aiType'
                            '${aiConfidence != null ? ' ($aiConfidence confidence)' : ''}',
                        note: [
                          if (aiAnalysis != null) aiAnalysis,
                          'Only a hint — check the photo yourself.',
                        ].join(' '),
                      ),
                  ],
                ),

                // ── MDRRMO and the teams ──
                _DetailSection(
                  title: 'Response',
                  children: [
                    if (approvedAt.isNotEmpty)
                      _InfoRow(
                        icon: Icons.verified_outlined,
                        label: 'Approved by MDRRMO',
                        value: approvedAt,
                      ),
                    if (_assignedTeams.isNotEmpty)
                      _InfoRow(
                        icon: Icons.groups_outlined,
                        label: 'Sent to',
                        value: _assignedTeamsLabel,
                      ),
                    _teamList(),
                  ],
                ),

                // ── What the team on scene reported (their MDRRMC report) ──
                if (_reportLine != null)
                  _DetailSection(
                    title: "Responders' report",
                    children: [
                      _InfoRow(
                        icon: Icons.description_outlined,
                        label: 'Report',
                        value: _reportLine!,
                      ),
                      ..._reportDetails(),
                      // The whole report and its PDF — for the team on it.
                      if (_iHaveJoined && incident['report_data'] is Map)
                        _InfoRow(
                          icon: Icons.picture_as_pdf_outlined,
                          label: 'Full report',
                          value: 'View the report and its PDF',
                          onTap: _openTeamReport,
                          actionIcon: Icons.chevron_right_rounded,
                          actionColor: const Color(0xFF1565C0),
                        ),
                    ],
                  ),

                const SizedBox(height: 16),

                // Resolved first: regardless of whether this responder
                // ever joined, once the incident is closed out there is
                // nothing left to do here — no navigating, no accepting/
                // declining, and the report can't be changed (MDRRMO
                // approved it). Shown instead of either action-button set
                // below.
                if (_isResolved) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: const [
                        Icon(
                          Icons.check_circle,
                          color: Color(0xFF2E7D32),
                          size: 20,
                        ),
                        SizedBox(width: 8),
                        Text(
                          'Incident Resolved',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF2E7D32),
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_iHaveJoined && incident['report_data'] is Map) ...[
                    const SizedBox(height: 12),
                    _viewReportButton(const Color(0xFF2E7D32)),
                  ],
                ] else if (_isUnderReview) ...[
                  // For Review: report sent — MDRRMO checks it (and may
                  // correct it), then marks the incident resolved or sends
                  // the report back. Not resolved until then (item 50).
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 16,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3E8FF),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        Padding(
                          padding: EdgeInsets.only(top: 1),
                          child: Icon(
                            Icons.hourglass_top_rounded,
                            color: Color(0xFF6D28D9),
                            size: 20,
                          ),
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'For Review',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF5B21B6),
                                  letterSpacing: 0.3,
                                ),
                              ),
                              SizedBox(height: 3),
                              Text(
                                'Report sent. Not resolved yet — MDRRMO is '
                                'checking your report (they may correct it) '
                                'and marks the incident resolved when they '
                                'approve it.',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: Color(0xFF5B21B6),
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_iHaveJoined) ...[
                    const SizedBox(height: 12),
                    // The report itself — it used to open the form, which
                    // only said "With MDRRMO for review".
                    _viewReportButton(const Color(0xFF6D28D9)),
                  ],
                ] else if (_isMswd) ...[
                  // MSWD reaches this screen from the Incident
                  // Locations map (kept visible to them for situational
                  // awareness — see responder_home.dart's isMswd), but
                  // they never respond to incidents, so no Accept/
                  // Decline here — just a plain explanation.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      vertical: 16,
                      horizontal: 16,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE3F2FD),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: const [
                        Icon(
                          Icons.info_outline,
                          color: Color(0xFF1565C0),
                          size: 20,
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'MSWD accounts manage evacuation centers, not '
                            'incident response.',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1565C0),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else if (_iHaveJoined) ...[
                  // Once this responder has already joined, "ACCEPT
                  // MISSION" no longer makes sense — but the old version
                  // just showed a permanently-disabled "YOU'RE RESPONDING"
                  // button with nowhere to go, a dead end for anyone
                  // reaching this incident from Accepted Missions. Same
                  // NavigationScreen/IncidentResolutionScreen destinations
                  // the standalone incident_detail.dart already uses.
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton.icon(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => NavigationScreen(
                            destinationLat: _lat,
                            destinationLng: _lng,
                            destinationLabel:
                                incident['location']?.toString() ?? 'Incident',
                            incidentId: incident['id'] is int
                                ? incident['id'] as int
                                : int.tryParse('${incident['id']}'),
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.navigation, size: 20),
                      label: const Text(
                        'START NAVIGATING',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0D1B4C),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _reportButton(),
                  // Backup (item 55): REQUEST BACKUP — one request waits at
                  // a time. The latest request and MDRRMO's answer are in
                  // the notes at the top.
                  if (_canRequestBackup && !_backupWaiting) ...[
                    const SizedBox(height: 12),
                    _requestBackupButton(again: _latestBackup != null),
                  ],
                ] else ...[
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed:
                          (_missionChoice == null &&
                              !_iHaveJoined &&
                              !_isSubmitting)
                          ? _handleAccept
                          : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF2E9E4F),
                        disabledBackgroundColor: const Color(
                          0xFF2E9E4F,
                        ).withOpacity(0.5),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: _isSubmitting
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2.5,
                              ),
                            )
                          : Text(
                              _hasResponders
                                  ? 'JOIN AS BACKUP'
                                  : 'ACCEPT MISSION',
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.6,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: OutlinedButton(
                      onPressed:
                          (_missionChoice == null &&
                              !_iHaveJoined &&
                              !_isSubmitting)
                          ? _handleDecline
                          : null,
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: Colors.grey[300]!, width: 1.5),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(30),
                        ),
                      ),
                      child: Text(
                        'DECLINE',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.6,
                          color: Colors.grey[700],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Request Backup (item 55): the team on scene says which team(s) they need
/// and what for, and it's sent to MDRRMO (ApiService.requestBackup). Closes
/// with the server's reply — message and the incident; already_waiting
/// when a request was already waiting for MDRRMO.
class _BackupRequestSheet extends StatefulWidget {
  final int incidentId;

  /// This responder's team: "More of your team" on its choice.
  final String? myAgency;

  const _BackupRequestSheet({required this.incidentId, this.myAgency});

  @override
  State<_BackupRequestSheet> createState() => _BackupRequestSheetState();
}

class _BackupRequestSheetState extends State<_BackupRequestSheet> {
  static const Color _orange = Color(0xFFEA580C);
  static const Color _ink = Color(0xFF1A1A2E);

  /// Quick picks for what's needed — tapping one adds it to the text.
  static const List<String> _quickNeeds = [
    'More people',
    'Medical help for the injured',
    'Rescue tools',
    'Another fire truck',
    'Traffic and crowd control',
  ];

  final Set<String> _teams = {};
  final TextEditingController _needs = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _needs.dispose();
    super.dispose();
  }

  void _addNeed(String need) {
    final String text = _needs.text.trim();
    if (text.toLowerCase().contains(need.toLowerCase())) return;
    final String next = text.isEmpty
        ? need
        : '$text, ${need[0].toLowerCase()}${need.substring(1)}';
    _needs.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    setState(() => _error = null);
  }

  Future<void> _send() async {
    final String needs = _needs.text.trim();
    if (_teams.isEmpty) {
      setState(() => _error = 'Choose the team you need.');
      return;
    }
    if (needs.length < 3) {
      setState(
        () => _error = 'Say what you need, e.g. more people or rescue tools.',
      );
      return;
    }

    setState(() {
      _sending = true;
      _error = null;
    });

    final result = await ApiService.requestBackup(
      widget.incidentId,
      // In the order MDRRMO lists the teams.
      teams: _responseTeams.keys.where(_teams.contains).toList(),
      needs: needs,
    );
    if (!mounted) return;

    final data = result.data;
    if (result.success) {
      Navigator.pop(
        context,
        data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
      );
      return;
    }
    // One is already waiting: close, and the screen shows that one.
    if (result.statusCode == 409 && data is Map && data['incident'] is Map) {
      Navigator.pop(context, {
        ...Map<String, dynamic>.from(data),
        'already_waiting': true,
      });
      return;
    }
    setState(() {
      _sending = false;
      _error = result.error ?? 'Could not request backup. Please try again.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFEDD5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.group_add_rounded,
                      color: _orange,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      'Request backup',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                        color: _ink,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                // Item 64: MDRRMO decides; no promise of a team.
                'MDRRMO gets your request and decides which teams to send. '
                "You'll get a notification when they answer.",
                style: TextStyle(
                  fontSize: 13,
                  color: Colors.grey[600],
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Which team do you need?',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                  color: _ink,
                ),
              ),
              const SizedBox(height: 8),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.9,
                children: [
                  for (final team in _responseTeams.entries)
                    _teamChoice(team.key, team.value),
                ],
              ),
              const SizedBox(height: 18),
              const Text(
                'What do you need?',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.bold,
                  color: _ink,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final need in _quickNeeds)
                    ActionChip(
                      label: Text(need),
                      onPressed: _sending ? null : () => _addNeed(need),
                      labelStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF9A3412),
                      ),
                      backgroundColor: const Color(0xFFFFF7ED),
                      side: const BorderSide(color: Color(0xFFFED7AA)),
                      shape: const StadiumBorder(),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _needs,
                enabled: !_sending,
                maxLength: 255,
                minLines: 2,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                decoration: InputDecoration(
                  hintText: 'e.g. Two people trapped — bring rescue tools.',
                  hintStyle: TextStyle(color: Colors.grey[400], fontSize: 14),
                  filled: true,
                  fillColor: const Color(0xFFF7F8FA),
                  contentPadding: const EdgeInsets.all(14),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey[300]!),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: Colors.grey[300]!),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: _orange, width: 1.6),
                  ),
                ),
              ),
              if (_error != null) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      color: Color(0xFFDC2626),
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFDC2626),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
              ],
              const SizedBox(height: 4),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: _sending ? null : _send,
                  icon: _sending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.send_rounded, size: 20),
                  label: Text(
                    _sending ? 'SENDING…' : 'SEND REQUEST',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.6,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _orange,
                    disabledBackgroundColor: _orange.withOpacity(0.6),
                    foregroundColor: Colors.white,
                    disabledForegroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(30),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One team to tick: its code and name — "More of your team" on yours.
  Widget _teamChoice(String code, String name) {
    final bool picked = _teams.contains(code);
    final bool mine = code == widget.myAgency;
    return InkWell(
      onTap: _sending
          ? null
          : () => setState(() {
              picked ? _teams.remove(code) : _teams.add(code);
              _error = null;
            }),
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: picked ? const Color(0xFFFFF7ED) : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: picked ? _orange : const Color(0xFFE0E3EA),
            width: picked ? 1.8 : 1.2,
          ),
        ),
        child: Row(
          children: [
            Icon(
              picked
                  ? Icons.check_box_rounded
                  : Icons.check_box_outline_blank_rounded,
              color: picked ? _orange : Colors.grey[400],
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    code,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                    ),
                  ),
                  Text(
                    mine ? 'More of your team' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;

  /// Grey text under the value: who they are, how sure, what to do…
  final String? note;

  /// The note's color when it's a warning (an approximate GPS pin).
  final Color? noteColor;

  /// Makes the row tappable, with [actionIcon] in a circle at its end — a
  /// call button unless it says otherwise (the GPS pin copies).
  final VoidCallback? onTap;
  final IconData actionIcon;
  final Color actionColor;

  /// Regular weight, for longer text (the description).
  final bool plainValue;

  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.note,
    this.noteColor,
    this.onTap,
    this.actionIcon = Icons.call,
    this.actionColor = const Color(0xFF2E7D32),
    this.plainValue = false,
  });

  @override
  Widget build(BuildContext context) {
    final row = _row();
    if (onTap == null) return row;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: row,
    );
  }

  Widget _row() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: Colors.grey[500], size: 22),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  color: Colors.grey[500],
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                value,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: plainValue ? FontWeight.w500 : FontWeight.bold,
                  color: onTap == null
                      ? const Color(0xFF1A1A2E)
                      : const Color(0xFF1565C0),
                  height: 1.4,
                ),
              ),
              if (note != null) ...[
                const SizedBox(height: 2),
                Text(
                  note!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: noteColor ?? Colors.grey[600],
                    fontWeight: noteColor == null
                        ? FontWeight.normal
                        : FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (onTap != null) _RoundAction(icon: actionIcon, color: actionColor),
      ],
    );
  }
}

/// The round button at the end of a row: call, copy…
class _RoundAction extends StatelessWidget {
  final IconData icon;
  final Color color;

  /// Null when the whole row is the button (see [_InfoRow]).
  final VoidCallback? onTap;
  final String? tooltip;

  const _RoundAction({
    required this.icon,
    required this.color,
    this.onTap,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final Widget circle = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, color: color, size: 18),
    );
    if (onTap == null) return circle;
    final Widget button = InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: circle,
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// A small rounded label at the top: the priority (filled) or where the
/// incident stands.
class _DetailChip extends StatelessWidget {
  final String label;
  final Color color;
  final bool filled;

  const _DetailChip({
    required this.label,
    required this.color,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: filled ? color : color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.bold,
          color: filled ? Colors.white : color,
        ),
      ),
    );
  }
}

/// One group of details on Incident Details — Location, Reporter, What
/// happened, Response — in a light card with its name on top.
class _DetailSection extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _DetailSection({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F9FC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE8EBF2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: Colors.grey[600],
            ),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// [value] as trimmed text, or null when it's missing or blank.
/// "12 m", "250 m", "1.2 km" — how close a GPS pin is (item 59). Same
/// rounding as the admin panel.
String _distanceText(int meters) {
  if (meters >= 1000) {
    final km = (meters / 1000).toStringAsFixed(1);
    return '${km.endsWith('.0') ? km.substring(0, km.length - 2) : km} km';
  }
  if (meters < 20) return '${meters < 1 ? 1 : meters} m';
  return '${(meters / 5).round() * 5} m';
}

/// "12 minutes", "1 hour", "3 hours", "2 days".
String _minutesText(int minutes) {
  if (minutes < 60) return minutes == 1 ? '1 minute' : '$minutes minutes';
  final hours = (minutes / 60).floor();
  if (hours < 24) return hours == 1 ? '1 hour' : '$hours hours';
  final days = (hours / 24).floor();
  return days == 1 ? '1 day' : '$days days';
}

String? _textOrNull(dynamic value) {
  final text = (value ?? '').toString().trim();
  return text.isEmpty ? null : text;
}
