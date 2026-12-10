import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../api/mobile_api.dart';
import '../api/models.dart';
import '../config.dart';
import '../i18n.dart';
import '../job_rules.dart';
import '../services/client_info.dart';
import '../services/location_service.dart';
import '../services/session.dart';
import '../settings.dart';
import '../theme.dart';
import '../widgets/feedback.dart';
import '../widgets/org_picker_sheet.dart';
import '../widgets/update_required_dialog.dart';

/// Состояние поиска организаций по ИНН.
enum _Lookup { idle, loading, done, failed }

/// Приводит текст поля к виду `+998 XX XXX-XX-XX` по мере ввода.
class _UzPhoneFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final text = formatUzPhone(newValue.text);
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }
}

/// Новая работа на сегодня: на выезде (с местом) или удалённо, 1–4 фото.
class JobFormScreen extends StatefulWidget {
  const JobFormScreen({super.key});

  @override
  State<JobFormScreen> createState() => _JobFormScreenState();
}

class _JobFormScreenState extends State<JobFormScreen> {
  static const _defaultDuration = Duration(minutes: 30);
  static const _photoMaxWidth = 1600.0;
  static const _photoQuality = 75;
  static const _pickerAlreadyActive = 'already_active';

  final _inn = TextEditingController();
  final _org = TextEditingController();
  final _description = TextEditingController();
  final _murojaat = TextEditingController();
  final _applicant = TextEditingController();
  final _applicantPhone = TextEditingController();
  final _picker = ImagePicker();

  JobKind _kind = JobKind.offline;
  int? _workTypeId;
  late TimeOfDay _started;
  late TimeOfDay _finished;
  final List<File> _photos = [];

  _Lookup _lookup = _Lookup.idle;
  List<OrgMatch> _orgs = const [];
  OrgMatch? _selectedOrg;
  String? _lookupError;

  double? _lat;
  double? _lon;
  String? _address;
  String? _placeError;
  bool _locating = false;
  bool _sending = false;
  bool _submitted = false;
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    final now = tashkentNow();
    _finished = TimeOfDay.fromDateTime(now);
    _started = TimeOfDay.fromDateTime(now.subtract(_defaultDuration));
    _locate();
  }

  @override
  void dispose() {
    for (final c in [_inn, _org, _description, _murojaat, _applicant, _applicantPhone]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Организация вводится вручную, когда справочник ничего не дал или не ответил.
  bool get _manualOrg =>
      _lookup == _Lookup.failed || (_lookup == _Lookup.done && _orgs.isEmpty);

  bool get _chooseOrg => _lookup == _Lookup.done && _orgs.length > 1;

  void _onInnChanged(String _) {
    final inn = _inn.text;

    // Любое изменение ИНН обнуляет прежний поиск, выбор и ручное название
    setState(() {
      _lookup = _Lookup.idle;
      _orgs = const [];
      _selectedOrg = null;
      _lookupError = null;
      _org.clear();
    });

    if (isValidInn(inn)) _findOrgs();
  }

  Future<void> _findOrgs() async {
    final inn = _inn.text;
    setState(() {
      _lookup = _Lookup.loading;
      _lookupError = null;
    });

    try {
      final orgs = await MobileApi.instance.organizationsByInn(inn);
      // ИНН успели изменить — ответ устарел
      if (!mounted || _inn.text != inn) return;
      setState(() {
        _orgs = orgs;
        _selectedOrg = orgs.length == 1 ? orgs.first : null;
        _lookup = _Lookup.done;
      });
    } catch (e) {
      if (!mounted || _inn.text != inn) return;
      setState(() {
        _lookup = _Lookup.failed;
        _lookupError = errorText(e);
      });
    }
  }

  Future<void> _pickOrg() async {
    final picked = await showOrgPicker(context, _orgs);
    if (picked != null && mounted) setState(() => _selectedOrg = picked);
  }

  Future<void> _locate() async {
    setState(() {
      _locating = true;
      _placeError = null;
    });

    final result = await LocationService.current();
    if (!mounted) return;
    if (!result.isOk) {
      setState(() {
        _locating = false;
        _placeError = _problemText(result.problem!);
      });
      return;
    }

    final pos = result.position!;
    setState(() {
      _lat = pos.latitude;
      _lon = pos.longitude;
    });
    try {
      final address = await MobileApi.instance.geocode(pos.latitude, pos.longitude);
      if (mounted) setState(() => _address = address);
    } catch (_) {
      // адрес не обязателен — сервер дозаполнит его сам
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  static String _problemText(LocationProblem p) => switch (p) {
        LocationProblem.serviceOff => t('gpsOff'),
        LocationProblem.denied => t('gpsDenied'),
        LocationProblem.deniedForever => t('gpsDeniedForever'),
        LocationProblem.unavailable => t('gpsUnavailable'),
      };

  Future<void> _addPhoto(ImageSource source) async {
    // Повторное нажатие, пока камера или галерея ещё открыты, роняло приложение
    // с PlatformException(already_active)
    if (_picking || _photos.length >= AppConfig.maxJobPhotos) return;
    _picking = true;

    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: _photoMaxWidth,
        imageQuality: _photoQuality,
      );
      if (picked != null && mounted) setState(() => _photos.add(File(picked.path)));
    } on PlatformException catch (e) {
      if (e.code != _pickerAlreadyActive) rethrow;
    } finally {
      _picking = false;
    }
  }

  Future<void> _pickTime(bool start) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: start ? _started : _finished,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null) return;
    setState(() => start ? _started = picked : _finished = picked);
  }

  /// Время сегодняшнего дня по Ташкенту → момент (UTC) для сервера.
  DateTime _moment(TimeOfDay time) {
    final now = tashkentNow();
    return DateTime.utc(now.year, now.month, now.day, time.hour, time.minute)
        .subtract(AppConfig.tashkentOffset);
  }

  String? _validate() {
    if (_workTypeId == null) return t('chooseWorkType');
    if (!isValidInn(_inn.text)) return t('innInvalid');
    if (_lookup == _Lookup.loading) return t('orgLookupWait');
    if (_chooseOrg && _selectedOrg == null) return t('orgChoose');
    if (_manualOrg && _org.text.trim().isEmpty) return t('orgNameRequired');
    if (_description.text.trim().isEmpty) return t('required');
    if (_applicant.text.trim().isEmpty) return t('applicantRequired');
    if (normalizeUzPhone(_applicantPhone.text) == null) return t('phoneInvalid');

    final started = _moment(_started);
    final finished = _moment(_finished);
    if (finished.isBefore(started)) return t('timeOrder');
    if (finished.isAfter(DateTime.now().toUtc().add(const Duration(minutes: 2)))) return t('timeFuture');

    if (_kind == JobKind.offline && (_lat == null || _lon == null)) return t('needPlace');
    if (_photos.length < AppConfig.minJobPhotos) return t('needPhoto');

    return null;
  }

  Future<void> _submit() async {
    setState(() => _submitted = true);
    final problem = _validate();
    if (problem != null) {
      showError(context, problem);
      return;
    }

    setState(() => _sending = true);
    try {
      final client = await ClientInfo.get();
      final job = NewJob(
        kind: _kind,
        workTypeId: _workTypeId!,
        orgName: _selectedOrg?.name ?? _org.text.trim(),
        orgInn: _inn.text,
        organizationId: _selectedOrg?.id,
        description: _description.text.trim(),
        murojaatNo: _murojaat.text.trim(),
        applicantName: _applicant.text.trim(),
        applicantPhone: normalizeUzPhone(_applicantPhone.text)!,
        appVersion: client.appVersion,
        address: _address,
        lat: _lat,
        lon: _lon,
        startedAt: _moment(_started),
        finishedAt: _moment(_finished),
      );
      await MobileApi.instance.createJob(job, _photos);
      if (!mounted) return;
      showOk(context, t('sent'));
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      if (isUpdateRequired(e)) {
        await showUpdateRequiredDialog(context);
      } else {
        showError(context, errorText(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tone = Tone.of(context);
    final lang = AppSettings.instance.lang;
    final types = Session.instance.workTypes;

    return Scaffold(
      appBar: AppBar(title: Text(t('newJob'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            SegmentedButton<JobKind>(
              segments: [
                ButtonSegment(
                  value: JobKind.offline,
                  icon: const Icon(Icons.place_rounded),
                  label: Text(t('kindOffline')),
                ),
                ButtonSegment(
                  value: JobKind.online,
                  icon: const Icon(Icons.call_rounded),
                  label: Text(t('kindOnline')),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
            if (_kind == JobKind.online)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(t('kindOnlineHint'), style: TextStyle(fontSize: 12.5, color: tone.muted)),
              ),
            const SizedBox(height: 16),
            _label(t('workType'), tone),
            DropdownButtonFormField<int>(
              initialValue: _workTypeId,
              isExpanded: true,
              hint: Text(t('chooseWorkType')),
              items: [
                for (final w in types) DropdownMenuItem(value: w.id, child: Text(w.name(lang))),
              ],
              onChanged: (v) => setState(() => _workTypeId = v),
              decoration: InputDecoration(
                errorText: _submitted && _workTypeId == null ? t('required') : null,
              ),
            ),
            const SizedBox(height: 14),
            _field(
              _inn,
              t('orgInn'),
              tone,
              required: true,
              keyboard: TextInputType.number,
              formatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(innLength)],
              onChanged: _onInnChanged,
              error: _submitted && !isValidInn(_inn.text) ? t('innInvalid') : null,
            ),
            _orgSection(tone),
            _field(_description, t('description'), tone, required: true, lines: 3),
            _field(_murojaat, '${t('murojaatNo')} (${t('optional')})', tone),
            _field(_applicant, t('applicantName'), tone, required: true),
            _field(
              _applicantPhone,
              t('applicantPhone'),
              tone,
              required: true,
              keyboard: TextInputType.number,
              formatters: [_UzPhoneFormatter()],
              error: _submitted && _applicantPhone.text.trim().isNotEmpty && normalizeUzPhone(_applicantPhone.text) == null
                  ? t('phoneInvalid')
                  : null,
            ),
            Row(
              children: [
                Expanded(child: _timeBox(t('started'), _started, () => _pickTime(true), tone)),
                const SizedBox(width: 10),
                Expanded(child: _timeBox(t('finished'), _finished, () => _pickTime(false), tone)),
              ],
            ),
            const SizedBox(height: 16),
            _placeCard(tone),
            const SizedBox(height: 16),
            _photosCard(tone),
            const SizedBox(height: 22),
            _sending
                ? const Center(child: CircularProgressIndicator())
                : GradientButton(label: t('send'), icon: Icons.send_rounded, onPressed: _submit),
          ],
        ),
      ),
    );
  }

  Widget _label(String text, Tone tone) => Padding(
        padding: const EdgeInsets.only(bottom: 6, left: 2),
        child: Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tone.muted)),
      );

  Widget _field(
    TextEditingController controller,
    String label,
    Tone tone, {
    bool required = false,
    int lines = 1,
    TextInputType? keyboard,
    List<TextInputFormatter>? formatters,
    ValueChanged<String>? onChanged,
    String? error,
  }) {
    final missing = required && _submitted && controller.text.trim().isEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(required ? '$label *' : label, tone),
          TextField(
            controller: controller,
            minLines: lines,
            maxLines: lines,
            keyboardType: keyboard,
            inputFormatters: formatters,
            onChanged: (v) {
              onChanged?.call(v);
              if (_submitted) setState(() {});
            },
            decoration: InputDecoration(errorText: error ?? (missing ? t('required') : null)),
          ),
        ],
      ),
    );
  }

  /// Организация по найденному ИНН: карточка, выбор из списка или ручной ввод.
  Widget _orgSection(Tone tone) {
    switch (_lookup) {
      case _Lookup.idle:
        return const SizedBox.shrink();
      case _Lookup.loading:
        return const Padding(
          padding: EdgeInsets.only(bottom: 14),
          child: Center(child: CircularProgressIndicator()),
        );
      case _Lookup.failed:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8, left: 2),
              child: Text(
                '${t('orgLookupFailed')}: $_lookupError',
                style: const TextStyle(color: Brand.red, fontSize: 12.5),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _findOrgs,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(t('retry')),
              ),
            ),
            _field(_org, t('orgNameManual'), tone, required: true),
          ],
        );
      case _Lookup.done:
        if (_orgs.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8, left: 2),
                child: Text(t('orgNotFound'), style: TextStyle(color: tone.muted, fontSize: 12.5)),
              ),
              _field(_org, t('orgNameManual'), tone, required: true),
            ],
          );
        }

        return _orgs.length == 1 ? _orgCard(_orgs.first, tone) : _orgChooser(tone);
    }
  }

  Widget _orgCard(OrgMatch org, Tone tone) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: AppCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t('orgName'),
                  style: TextStyle(fontSize: 12.5, color: tone.muted, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(org.name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      );

  Widget _orgChooser(Tone tone) {
    final selected = _selectedOrg;
    final missing = _submitted && selected == null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label('${t('orgChoose')} *', tone),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _pickOrg,
            child: InputDecorator(
              decoration: InputDecoration(
                errorText: missing ? t('required') : null,
                suffixIcon: const Icon(Icons.arrow_drop_down_rounded),
              ),
              child: Text(
                selected?.name ?? t('orgChoose'),
                style: TextStyle(color: selected == null ? tone.muted : null),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _timeBox(String label, TimeOfDay time, VoidCallback onTap, Tone tone) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _label(label, tone),
          OutlinedButton.icon(
            onPressed: onTap,
            icon: const Icon(Icons.schedule_rounded, size: 18),
            label: Text(
              '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
              style: const TextStyle(fontSize: 16),
            ),
          ),
        ],
      );

  Widget _placeCard(Tone tone) {
    final needed = _kind == JobKind.offline;
    final String text;
    if (_locating) {
      text = t('placeDetecting');
    } else if (_placeError != null) {
      text = _placeError!;
    } else {
      text = _address ??
          (_lat != null ? '${_lat!.toStringAsFixed(5)}, ${_lon!.toStringAsFixed(5)}' : '—');
    }

    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          IconChip(
            Icons.my_location_rounded,
            color: _placeError != null && needed ? Brand.red : Brand.indigo,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(needed ? '${t('place')} *' : t('place'),
                    style: TextStyle(fontSize: 12.5, color: tone.muted, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          TextButton(onPressed: _locating ? null : _locate, child: Text(t('placeRefresh'))),
        ],
      ),
    );
  }

  Widget _photosCard(Tone tone) {
    final canAdd = _photos.length < AppConfig.maxJobPhotos;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _label('${t('photos')} * · ${_photos.length} / ${AppConfig.maxJobPhotos}', tone),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < _photos.length; i++)
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.file(_photos[i], width: 84, height: 84, fit: BoxFit.cover),
                  ),
                  Positioned(
                    right: 2,
                    top: 2,
                    child: InkWell(
                      onTap: () => setState(() => _photos.removeAt(i)),
                      child: const CircleAvatar(
                        radius: 12,
                        backgroundColor: Colors.black54,
                        child: Icon(Icons.close, size: 15, color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            if (canAdd) ...[
              _photoButton(Icons.photo_camera_rounded, t('camera'), () => _addPhoto(ImageSource.camera), tone),
              _photoButton(Icons.photo_library_rounded, t('gallery'), () => _addPhoto(ImageSource.gallery), tone),
            ],
          ],
        ),
        if (_submitted && _photos.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 2),
            child: Text(t('needPhoto'), style: const TextStyle(color: Brand.red, fontSize: 12.5)),
          ),
      ],
    );
  }

  Widget _photoButton(IconData icon, String label, VoidCallback onTap, Tone tone) => InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          width: 84,
          height: 84,
          decoration: BoxDecoration(
            color: tone.sunken,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tone.border),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: tone.muted),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(fontSize: 11.5, color: tone.muted)),
            ],
          ),
        ),
      );
}
