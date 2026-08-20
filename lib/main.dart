import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'core/config/app_config.dart';
import 'core/network/api_client.dart';
import 'core/storage/catalog_cache.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/ui/app_system_ui.dart';
import 'modules/admin/services/admin_service.dart';
import 'modules/auth/screens/captain_login_screen.dart';
import 'modules/auth/services/auth_service.dart';
import 'modules/common/screens/operator_setup_screen.dart';
import 'modules/courier/services/delivery_service.dart';
import 'modules/driver/providers/driver_provider_context.dart';
import 'modules/driver/screens/driver_pending_approval_screen.dart';
import 'modules/driver/screens/driver_shell.dart';
import 'modules/driver/services/driver_service.dart';
import 'modules/marketplace/services/customer_checkout_service.dart';
import 'modules/marketplace/services/customer_service.dart';
import 'modules/merchant/services/merchant_service.dart';
import 'modules/notifications/services/push_notification_inbox.dart';
import 'modules/notifications/services/push_notification_service.dart';
import 'modules/notifications/widgets/push_notification_lifecycle_scope.dart';
import 'modules/taxi/models/taxi_request.dart';
import 'modules/taxi/providers/taxi_provider.dart';
import 'modules/taxi/screens/driver/driver_trip_screen.dart';
import 'providers/app_provider.dart';
import 'providers/app_shell_context.dart';
import 'providers/app_shell_provider.dart';
import 'services/app_config_service.dart';
import 'services/app_location_service.dart';
import 'services/feature_config.dart';
import 'services/incoming_call_coordinator.dart';
import 'services/supabase_service.dart';
import 'services/taxi_alert_bridge.dart';
import 'services/taxi_request_coordinator.dart';
import 'modules/chat/utils/chat_navigation.dart';
import 'widgets/exit_confirm_scope.dart';
import 'widgets/location_required_gate.dart';

/// تطبيق كابتن الغيث — سائق التاكسي فقط.
/// دور السائق يبقى في تطبيق الغيث حتى اكتمال النشر على المتاجر.
Future<void> main() async {
  ErrorWidget.builder = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    return const AppErrorFallback();
  };

  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    debugPrint('FLUTTER_ERROR: ${details.exceptionAsString()}');
  };

  runZonedGuarded<Future<void>>(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      PlatformDispatcher.instance.onError = (error, stack) {
        debugPrint('PLATFORM_ERROR: $error');
        return true;
      };

      final authService = AuthService();
      final merchantService = MerchantService();
      final customerService = CustomerService();
      final taxiProvider = TaxiProvider();
      final customerCheckoutService = CustomerCheckoutService();
      final driverService = DriverService();
      final deliveryService = DeliveryService();
      final adminService = AdminService();
      final appShellProvider = AppShellProvider(authService: authService);

      ApiClient.onSessionExpired = () {
        debugPrint('SESSION_EXPIRED: auto logout triggered');
        authService.resetAll();
      };

      runApp(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: authService),
            ChangeNotifierProvider.value(value: merchantService),
            ChangeNotifierProvider.value(value: customerService),
            ChangeNotifierProvider.value(value: taxiProvider),
            ChangeNotifierProvider.value(value: customerCheckoutService),
            ChangeNotifierProvider.value(value: driverService),
            ChangeNotifierProvider.value(value: deliveryService),
            ChangeNotifierProvider.value(value: adminService),
            ChangeNotifierProvider.value(value: appShellProvider),
            ChangeNotifierProvider(
              create: (_) => AppProvider(
                authService: authService,
                merchantService: merchantService,
                customerService: customerService,
                taxiProvider: taxiProvider,
                customerCheckoutService: customerCheckoutService,
                driverService: driverService,
                deliveryService: deliveryService,
                adminService: adminService,
                appShellProvider: appShellProvider,
              ),
            ),
          ],
          child: const CaptainApp(),
        ),
      );

      _bootstrapAsync();
    },
    (error, stack) {
      debugPrint('ZONE_ERROR: $error');
    },
  );
}

Future<void> _bootstrapAsync() async {
  try {
    AppConfig.validate(throwOnError: false);
    await CatalogCache.init();
    await AppConfigService.instance.init();
    await SupabaseService.initialize();
    await PushNotificationService.instance.initialize();
    unawaited(AppLocationService.instance.requestAccessOnAppOpen());
    await FeatureConfig().load();
    await configureAppSystemUi();
    try {
      await initializeDateFormatting('ar', null);
    } catch (_) {
      debugPrint('INIT_LOCALE: ar locale not available');
    }
  } catch (e) {
    debugPrint('Bootstrap error: $e');
  }
}

class AppErrorFallback extends StatelessWidget {
  const AppErrorFallback({super.key});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        color: AppColors.scaffold,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: const [
                Icon(Icons.refresh_rounded, size: 56, color: AppColors.accent),
                SizedBox(height: 16),
                Text(
                  'حدث خطأ غير متوقع',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFF1A1A1A),
                  ),
                ),
                SizedBox(height: 8),
                Text(
                  'يرجى إعادة فتح التطبيق. إذا استمرت المشكلة تواصل مع الدعم.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 14,
                    height: 1.6,
                    color: Color(0xFF666666),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class CaptainApp extends StatefulWidget {
  const CaptainApp({super.key});

  @override
  State<CaptainApp> createState() => _CaptainAppState();
}

class _CaptainAppState extends State<CaptainApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  bool _forcingDriverRole = false;

  @override
  void initState() {
    super.initState();
    PushNotificationService.setRootNavigatorKey(_navigatorKey);
    unawaited(TaxiAlertBridge.ensureInitialized());

    PushNotificationInbox.onTaxiNotificationTapped = (data) {
      final nav = _navigatorKey.currentState;
      if (nav == null || !nav.mounted) return;
      final requestId =
          (data['id'] ?? data['requestId'] ?? '').toString().trim();
      nav.context.read<AppShellProvider>().handleNotificationOpen({
        'eventKey': 'taxi:pool_new',
        'role': 'driver',
        'orderId': requestId,
        'audience': 'driver',
      });
      final taxi = nav.context.read<TaxiProvider>();
      final request = TaxiRequest.fromMap(Map<String, dynamic>.from(data));
      final hasCoreData =
          (request.pickupAddress.isNotEmpty ||
              request.dropoffAddress.isNotEmpty) &&
          (request.pickupLat != 0 || request.dropoffLat != 0);
      if (request.id.isNotEmpty) {
        if (hasCoreData) {
          taxi.injectIncomingRequest(request);
        } else {
          unawaited(() async {
            try {
              final remote = await taxi.getTaxiRequestById(request.id);
              if (remote != null && remote.id.isNotEmpty) {
                taxi.injectIncomingRequest(remote);
              }
            } catch (_) {}
          }());
        }
      }
      unawaited(taxi.fetchIncomingRequests());
      TaxiRequestCoordinator.presentFromMap(Map<String, dynamic>.from(data));
    };

    PushNotificationInbox.onTaxiRequestAction = (requestId, accepted, success) {
      final nav = _navigatorKey.currentState;
      if (nav == null || !nav.mounted) return;
      final taxi = nav.context.read<TaxiProvider>();
      unawaited(taxi.fetchIncomingRequests());
      if (accepted) {
        unawaited(taxi.loadDriverActiveRequest());
      }
      if (success) {
        ScaffoldMessenger.of(nav.context).showSnackBar(
          SnackBar(
            content: Text(
              accepted ? 'تم قبول الطلب بنجاح ✅' : 'تم رفض الطلب',
              style: const TextStyle(fontFamily: 'Cairo'),
            ),
            backgroundColor:
                accepted ? Colors.green.shade600 : Colors.grey.shade700,
            duration: const Duration(seconds: 2),
          ),
        );
        if (accepted) {
          unawaited(nav.push(
            MaterialPageRoute(builder: (_) => const DriverTripScreen()),
          ));
        }
      }
    };

    PushNotificationService.instance.onIncomingCall = (data) {
      IncomingCallCoordinator.present(data);
    };
    PushNotificationService.instance.onChatMessage = (data) {
      final nav = _navigatorKey.currentState;
      if (nav == null || !nav.mounted) return;
      unawaited(ChatNavigation.handlePushData(nav.context, data));
    };
    PushNotificationInbox.onIncomingCallTapped = (data) {
      IncomingCallCoordinator.present({
        'eventKey': 'call:incoming',
        ...data,
      });
    };
    PushNotificationInbox.onChatMessageTapped = (data) {
      final nav = _navigatorKey.currentState;
      if (nav == null || !nav.mounted) return;
      unawaited(ChatNavigation.handlePushData(nav.context, {
        'eventKey': 'chat:new',
        ...data,
      }));
    };

    PushNotificationService.instance.setOnNotificationOpened((data) {
      final nav = _navigatorKey.currentState;
      if (nav == null || !nav.mounted) return;
      final context = nav.context;
      final eventKey = data['eventKey']?.toString() ?? '';
      if (eventKey == 'call:incoming' || eventKey == 'call:cancelled') {
        IncomingCallCoordinator.present(data);
        return;
      }
      if (eventKey == 'chat:new') {
        unawaited(ChatNavigation.handlePushData(context, data));
        return;
      }
      if (eventKey == 'taxi:pool_new' &&
          data['audience']?.toString() == 'driver') {
        final requestId =
            (data['requestId'] ?? data['orderId'] ?? '').toString().trim();
        final requestData =
            PushNotificationInbox.taxiRequestDataFromMessageData(
                data, requestId);
        if (requestData != null &&
            (requestData['id'] as String? ?? '').isNotEmpty) {
          final taxi = context.read<TaxiProvider>();
          final request = TaxiRequest.fromMap(requestData);
          if (request.id.isNotEmpty) taxi.injectIncomingRequest(request);
          TaxiRequestCoordinator.presentFromMap(requestData);
        }
      }
      try {
        context.read<AppShellProvider>().handleNotificationOpen(data);
      } catch (_) {}
    });
  }

  Future<void> _ensureDriverRole(AuthService auth) async {
    if (_forcingDriverRole) return;
    if (!auth.hasPhoneSession) return;
    if (auth.userRole == 'driver') return;
    _forcingDriverRole = true;
    try {
      final app = context.read<AppProvider>();
      await app.setUserRole('driver');
    } catch (e) {
      debugPrint('CAPTAIN_FORCE_DRIVER_ROLE: $e');
    } finally {
      _forcingDriverRole = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    final appProvider = Provider.of<AppProvider>(context);
    final shell = context.watchShellProvider();
    final driver = context.watchDriverProvider();

    if (auth.hasPhoneSession && auth.userRole != 'driver') {
      unawaited(_ensureDriverRole(auth));
    }

    Widget getHome() {
      Widget wrapLocation(Widget child) => LocationRequiredGate(child: child);

      if (!auth.hasPhoneSession) {
        return const ExitConfirmScope(child: CaptainLoginScreen());
      }

      // انتظر اكتمال تحميل الحساب قبل قرار الإعداد/المنزل.
      if (appProvider.isLoadingAccountFromServer ||
          auth.isLoggingIn ||
          auth.isRestoring ||
          !auth.isReady) {
        return const ExitConfirmScope(child: _LoadingOverlay());
      }

      if (auth.userRole != 'driver') {
        return const ExitConfirmScope(child: _LoadingOverlay());
      }

      if (!driver.isDriverRegisteredForSession) {
        return wrapLocation(
          const ExitConfirmScope(child: OperatorSetupScreen(role: 'driver')),
        );
      }
      if (driver.isDriverApproved) {
        return wrapLocation(const ExitConfirmScope(child: DriverShell()));
      }
      return wrapLocation(
        const ExitConfirmScope(child: DriverPendingApprovalScreen()),
      );
    }

    return PushNotificationLifecycleScope(
      child: MaterialApp(
        title: 'كابتن الغيث',
        navigatorKey: _navigatorKey,
        debugShowCheckedModeBanner: false,
        themeMode: shell.themeMode,
        color: AppColors.scaffold,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        builder: (context, child) {
          return AppSystemUiScope(
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Material(
                  type: MaterialType.transparency,
                  child: child!,
                ),
              ),
            ),
          );
        },
        home: getHome(),
      ),
    );
  }
}

class _LoadingOverlay extends StatelessWidget {
  const _LoadingOverlay();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            SizedBox(height: 20),
            Text(
              'جاري تحميل بيانات الكابتن...',
              style: TextStyle(
                fontFamily: 'Cairo',
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: Color(0xFF666666),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
