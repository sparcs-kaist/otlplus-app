import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:otlplus/constants/enums.dart';
import 'package:otlplus/constants/url.dart';
import 'package:otlplus/models/lecture.dart';
import 'package:otlplus/models/custom_block.dart';
import 'package:otlplus/models/semester.dart';
import 'package:otlplus/models/timetable.dart';
import 'package:otlplus/models/user.dart';
import 'package:otlplus/repositories/timetable_repository.dart';
import 'package:otlplus/utils/export_file.dart';
import 'package:otlplus/utils/timetable_export.dart';

typedef TimetableFileWriter =
    Future<void> Function(ShareType type, Uint8List? bytes);

class TimetableModel extends ChangeNotifier {
  TimetableModel({
    required TimetableRepository repository,
    TimetableFileWriter? fileWriter,
    bool forTest = false,
  }) : _repository = repository,
       _fileWriter = fileWriter ?? writeFile {
    if (forTest) {
      _user = User(
        id: 0,
        email: 'email',
        studentId: 'studentId',
        firstName: 'firstName',
        lastName: 'lastName',
        majors: [],
        departments: [],
        myTimetableLectures: [],
        reviewWritableLectures: [],
        reviews: [],
      );
      _semesters = [
        Semester(
          year: 2024,
          semester: Season.fall.code,
          beginning: DateTime.now(),
          end: DateTime.now(),
        ),
      ];
      _summaries = [
        const TimetableListItem(
          id: 1,
          name: 'Timetable 1',
          year: 2024,
          semester: 3,
          timeTableOrder: 0,
        ),
      ];
      _timetables = [
        Timetable(id: -1, lectures: []),
        Timetable(id: 1, lectures: []),
      ];
      _loadedTimetableIds.addAll(_summaries.map((summary) => summary.id));
      _selectedSemesterIndex = 0;
      _isLoaded = true;
    }
  }

  final TimetableRepository _repository;

  final TimetableFileWriter _fileWriter;

  late User _user;
  User get user => _user;

  List<Semester> _semesters = <Semester>[];

  int _selectedSemesterIndex = 0;

  /// Total getter: notify-selected rebuilds can land in the load window
  /// where [_semesters] is momentarily empty; clamp instead of indexing
  /// blindly (Sentry OTL-APP-G, empty: -1 variant).
  Semester get selectedSemester => _semesters.isEmpty
      ? _loadSemestersFallback
      : _semesters[_selectedSemesterIndex.clamp(0, _semesters.length - 1)];

  static final Semester _loadSemestersFallback = Semester(
    year: DateTime.now().year,
    semester: Season.fall.code,
    beginning: DateTime.now(),
    end: DateTime.now().add(const Duration(days: 120)),
  );
  Season get selectedSeason {
    final season = Season.fromCode(selectedSemester.semester);
    if (season == null) {
      throw StateError(
        'Unsupported semester code: ${selectedSemester.semester}',
      );
    }
    return season;
  }

  List<TimetableListItem> _summaries = <TimetableListItem>[];
  List<TimetableListItem> get summaries =>
      List<TimetableListItem>.unmodifiable(_summaries);

  List<Timetable> _timetables = <Timetable>[];
  List<Timetable> get timetables => List<Timetable>.unmodifiable(_timetables);
  final Set<int> _loadedTimetableIds = <int>{};
  final Map<int, Future<Timetable>> _pendingTimetableLoads =
      <int, Future<Timetable>>{};

  Lecture? _tempLecture;
  Lecture? get tempLecture => _tempLecture;

  void setTempLecture(Lecture? lecture) {
    _tempLecture = lecture;
    notifyListeners();
  }

  static const int myTimetableIndex = 0;
  static const int _firstSavedTimetableIndex = myTimetableIndex + 1;

  int _selectedTimetableIndex = myTimetableIndex;
  int get selectedIndex => _selectedTimetableIndex;
  bool get isMyTimetable => isMyTimetableIndex(_selectedTimetableIndex);

  bool isMyTimetableIndex(int index) => index == myTimetableIndex;

  static final Timetable _reloadPlaceholder = Timetable(
    id: -1,
    lectures: const [],
  );

  /// Total getter: selectors re-run on every notification, including the
  /// reload window where [_timetables] is momentarily empty (e.g. moving to
  /// the previous semester), so this must never index blindly
  /// (Sentry OTL-APP-G).
  Timetable get currentTimetable => _timetables.isEmpty
      ? _reloadPlaceholder
      : _timetables[_selectedTimetableIndex.clamp(0, _timetables.length - 1)];

  TimetableViewMode _selectedMode = TimetableViewMode.classes;
  TimetableViewMode get selectedMode => _selectedMode;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _isLoaded = false;
  bool get isLoaded => _isLoaded;

  bool _loadFailed = false;
  bool get loadFailed => _loadFailed;

  Object? _error;
  Object? get error => _error;

  int _loadRequestId = 0;

  Future<void> loadSemesters({
    required User user,
    required List<Semester> semesters,
    Semester? currentSemester,
  }) async {
    _user = user;
    _summaries = <TimetableListItem>[];
    _timetables = <Timetable>[];
    _semesters = List<Semester>.of(semesters);
    if (_semesters.isEmpty) {
      _setLoadError(StateError('At least one semester is required'));
      return;
    }
    final currentSemesterIndex = currentSemester == null
        ? -1
        : _semesters.indexOf(currentSemester);
    _selectedSemesterIndex = currentSemesterIndex >= 0
        ? currentSemesterIndex
        : _semesters.length - 1;
    await _loadTimetable();
  }

  bool get canGoPreviousSemester => _selectedSemesterIndex > 0;

  bool goPreviousSemester() {
    if (!canGoPreviousSemester) return false;
    _selectedSemesterIndex--;
    unawaited(_loadTimetable());
    return true;
  }

  bool get canGoNextSemester => _selectedSemesterIndex < _semesters.length - 1;

  bool goNextSemester() {
    if (!canGoNextSemester) return false;
    _selectedSemesterIndex++;
    unawaited(_loadTimetable());
    return true;
  }

  void setIndex(int index) {
    if (index < 0 || index >= _timetables.length) return;
    _selectedTimetableIndex = index;
    notifyListeners();
    unawaited(_loadSelectedTimetable(index));
  }

  void setMode(TimetableViewMode mode) {
    _selectedMode = mode;
    notifyListeners();
  }

  /// Fetches my-timetable leniently for semester browsing.
  ///
  /// Degrades to null when the server refuses the term (4xx) OR answers 200
  /// with a payload the app cannot parse (older semester data shapes).
  /// Connection-level failures still rethrow so the retry screen survives.
  Future<Timetable?> _fetchMyTimetableLenient(int year, int seasonCode) async {
    try {
      return await _repository.fetchMyTimetable(year, seasonCode);
    } on DioException catch (exception) {
      final status = exception.response?.statusCode ?? 0;
      if (exception.response != null && status >= 400 && status < 500) {
        return null;
      }
      rethrow;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<bool> _loadTimetable() async {
    final requestId = ++_loadRequestId;
    final semester = selectedSemester;
    final selectServerTimetable = !isMyTimetable;
    _isLoading = true;
    _isLoaded = false;
    _loadFailed = false;
    _error = null;
    // Keep the last rendered timetable while fetching the next semester.
    // isLoaded remains false so these displayed records cannot be edited.
    _tempLecture = null;
    notifyListeners();

    try {
      // The academic timetable may be unavailable for a past term.
      // Saved timetable errors must remain visible, and browsing must never
      // create records.
      final results = await Future.wait<Object?>(<Future<Object?>>[
        _fetchMyTimetableLenient(semester.year, semester.semester),
        _repository.fetchBySemester(semester.year, semester.semester),
      ]);
      final primary = results[0] as Timetable?;
      final collection = results[1] as TimetableCollection;
      if (requestId != _loadRequestId) return false;
      _applyCollection(
        primary ?? _reloadPlaceholder,
        collection,
        selectServerTimetable: selectServerTimetable,
      );
      await _loadSelectedTimetable(_selectedTimetableIndex);
      if (requestId != _loadRequestId) return false;
      if (_loadFailed) return false;
      _isLoading = false;
      _isLoaded = true;
      notifyListeners();
      return true;
    } catch (exception) {
      if (requestId != _loadRequestId) return false;
      _setLoadError(exception);
      return false;
    }
  }

  void _applyCollection(
    Timetable primary,
    TimetableCollection collection, {
    int? preferredTimetableId,
    bool selectServerTimetable = false,
  }) {
    if (collection.summaries.length != collection.timetables.length) {
      throw StateError(
        'Timetable summaries and details must have equal length',
      );
    }
    for (var index = 0; index < collection.summaries.length; index++) {
      if (collection.summaries[index].id != collection.timetables[index].id) {
        throw StateError('Timetable summary/detail order is inconsistent');
      }
    }

    _summaries = List<TimetableListItem>.of(collection.summaries);
    _timetables = <Timetable>[primary, ...collection.timetables];
    _loadedTimetableIds
      ..clear()
      ..addAll(collection.loadedTimetableIds);

    if (preferredTimetableId != null) {
      final summaryIndex = _summaries.indexWhere(
        (summary) => summary.id == preferredTimetableId,
      );
      _selectedTimetableIndex = summaryIndex < 0
          ? myTimetableIndex
          : summaryIndex + _firstSavedTimetableIndex;
    } else if (selectServerTimetable && _summaries.isNotEmpty) {
      _selectedTimetableIndex = _firstSavedTimetableIndex;
    } else {
      _selectedTimetableIndex = myTimetableIndex;
    }
  }

  void _setLoadError(Object exception) {
    _error = exception;
    _isLoading = false;
    _isLoaded = false;
    _loadFailed = true;
    _selectedTimetableIndex = myTimetableIndex;
    _summaries = <TimetableListItem>[];
    _timetables = <Timetable>[];
    _loadedTimetableIds.clear();
    notifyListeners();
  }

  Future<void> retryLoad() async {
    await _loadTimetable();
  }

  Future<bool> createTimetable({
    List<Lecture>? lectures,
    List<CustomBlock> customBlocks = const <CustomBlock>[],
    int? sourceTimetableId,
  }) async {
    if (_semesters.isEmpty || !_isLoaded || _timetables.isEmpty) return false;
    final semester = selectedSemester;
    final requestId = _loadRequestId;
    try {
      _error = null;
      final id = await _repository.create(
        year: semester.year,
        semester: semester.semester,
        lectureIds: (lectures ?? <Lecture>[])
            .map((lecture) => lecture.id)
            .toList(growable: false),
        sourceTimetableId: sourceTimetableId,
      );
      Timetable? createdTimetable;
      if (customBlocks.isNotEmpty) {
        createdTimetable = await _repository.updateItems(
          summary: TimetableListItem(
            id: id,
            name: '',
            year: semester.year,
            semester: semester.semester,
            timeTableOrder: 0,
          ),
          addedCustomBlocks: customBlocks,
        );
      }
      var collection = await _repository.fetchBySemester(
        semester.year,
        semester.semester,
      );
      if (createdTimetable != null) {
        final index = collection.summaries.indexWhere(
          (summary) => summary.id == id,
        );
        if (index < 0) {
          throw StateError('Created timetable was not returned by the server');
        }
        final timetables = List<Timetable>.of(collection.timetables);
        timetables[index] = createdTimetable;
        collection = TimetableCollection(
          summaries: collection.summaries,
          timetables: timetables,
          loadedTimetableIds: <int>{...collection.loadedTimetableIds, id},
        );
      }
      if (requestId != _loadRequestId) return true;
      _applyCollection(_timetables.first, collection, preferredTimetableId: id);
      await _loadSelectedTimetable(_selectedTimetableIndex);
      if (!_loadedTimetableIds.contains(id)) return false;
      _isLoaded = true;
      _loadFailed = false;
      notifyListeners();
      return !isMyTimetable;
    } catch (exception) {
      _error = exception;
      notifyListeners();
      return false;
    }
  }

  List<Lecture> overlappingLectures(Lecture lecture) {
    if (!_hasEditableTimetable) return <Lecture>[];
    return currentTimetable.lectures
        .where(
          (timetableLecture) => lecture.classtimes.any(
            (thisClasstime) => timetableLecture.classtimes.any(
              (classtime) =>
                  classtime.day == thisClasstime.day &&
                  classtime.begin < thisClasstime.end &&
                  classtime.end > thisClasstime.begin,
            ),
          ),
        )
        .toList(growable: false);
  }

  bool _lectureMutationBusy = false;
  bool _customBlocksBusy = false;
  bool get customBlocksBusy => _customBlocksBusy;

  Future<bool> saveCustomBlock(int timetableId, CustomBlock block) async {
    if (!block.isValid ||
        !_hasEditableTimetable ||
        currentTimetable.id != timetableId)
      return false;
    if (currentTimetable.customBlocks.any(
      (other) => other.id != block.id && other.overlaps(block),
    ))
      return false;
    return _mutateCustomBlocks(
      timetableId,
      addedCustomBlocks: block.id == 0 ? <CustomBlock>[block] : const [],
      updatedCustomBlocks: block.id == 0 ? const [] : <CustomBlock>[block],
    );
  }

  Future<bool> deleteCustomBlock(int timetableId, int blockId) =>
      _mutateCustomBlocks(timetableId, deletedCustomBlockIds: <int>[blockId]);

  Future<bool> _mutateCustomBlocks(
    int timetableId, {
    List<CustomBlock> addedCustomBlocks = const <CustomBlock>[],
    List<int> deletedCustomBlockIds = const <int>[],
    List<CustomBlock> updatedCustomBlocks = const <CustomBlock>[],
  }) async {
    if (_customBlocksBusy ||
        _lectureMutationBusy ||
        !_hasEditableTimetable ||
        currentTimetable.id != timetableId)
      return false;
    final requestId = _loadRequestId;
    final summary = _currentSummary;
    _customBlocksBusy = true;
    _error = null;
    notifyListeners();
    try {
      final updated = await _repository.updateItems(
        summary: summary,
        addedCustomBlocks: addedCustomBlocks,
        deletedCustomBlockIds: deletedCustomBlockIds,
        updatedCustomBlocks: updatedCustomBlocks,
      );
      _replaceTimetable(updated, requestId);
      return true;
    } catch (exception) {
      if (requestId == _loadRequestId) _error = exception;
      return false;
    } finally {
      _customBlocksBusy = false;
      notifyListeners();
    }
  }

  Future<TimetableAddResult> addLecture({
    required Lecture lecture,
    bool replaceOverlaps = false,
  }) async {
    if (!_hasEditableTimetable || _customBlocksBusy || _lectureMutationBusy)
      return TimetableAddResult.failed;
    final summary = _currentSummary;
    final requestId = _loadRequestId;
    final hadError = _error != null;
    _error = null;
    final overlaps = overlappingLectures(lecture);
    if (overlaps.isNotEmpty && !replaceOverlaps) {
      if (hadError) notifyListeners();
      return TimetableAddResult.overlap;
    }

    _lectureMutationBusy = true;
    try {
      final updated = await _repository.updateItems(
        summary: summary,
        addedLectureIds: <int>[lecture.id],
        deletedLectureIds: overlaps
            .map((overlap) => overlap.id)
            .toList(growable: false),
      );
      _replaceTimetable(updated, requestId);
      notifyListeners();
      return TimetableAddResult.added;
    } catch (exception) {
      _error = exception;
      notifyListeners();
      return TimetableAddResult.failed;
    } finally {
      _lectureMutationBusy = false;
    }
  }

  Future<bool> removeLecture({required Lecture lecture}) async {
    if (!_hasEditableTimetable || _customBlocksBusy || _lectureMutationBusy)
      return false;
    final summary = _currentSummary;
    final requestId = _loadRequestId;
    _lectureMutationBusy = true;
    try {
      _error = null;
      final updated = await _repository.updateItems(
        summary: summary,
        deletedLectureIds: <int>[lecture.id],
      );
      _replaceTimetable(updated, requestId);
      notifyListeners();
      return true;
    } catch (exception) {
      _error = exception;
      notifyListeners();
      return false;
    } finally {
      _lectureMutationBusy = false;
    }
  }

  Future<bool> deleteTimetable() async {
    if (!_hasEditableTimetable) return false;
    try {
      _error = null;
      final deletedIndex = _selectedTimetableIndex;
      final deletedId = currentTimetable.id;
      await _repository.delete(currentTimetable.id);
      _summaries.removeAt(deletedIndex - _firstSavedTimetableIndex);
      _timetables.removeAt(deletedIndex);
      _selectedTimetableIndex = deletedIndex - _firstSavedTimetableIndex;
      if (_selectedTimetableIndex >= _timetables.length) {
        _selectedTimetableIndex = _timetables.length - 1;
      }
      _loadedTimetableIds.remove(deletedId);
      await _loadSelectedTimetable(_selectedTimetableIndex);
      notifyListeners();
      return true;
    } catch (exception) {
      _error = exception;
      notifyListeners();
      return false;
    }
  }

  // The dedicated my-timetable response is read-only. The server collection
  // contains only editable user-created timetable summaries.
  bool get _hasEditableTimetable =>
      _isLoaded &&
      !isMyTimetable &&
      _selectedTimetableIndex < _timetables.length &&
      _selectedTimetableIndex - _firstSavedTimetableIndex < _summaries.length &&
      _loadedTimetableIds.contains(currentTimetable.id);

  TimetableListItem get _currentSummary =>
      _summaries[_selectedTimetableIndex - _firstSavedTimetableIndex];

  void _replaceTimetable(Timetable timetable, int requestId) {
    if (requestId != _loadRequestId) return;
    final index = _timetables.indexWhere((table) => table.id == timetable.id);
    if (index >= _firstSavedTimetableIndex) {
      _timetables[index] = timetable;
      _loadedTimetableIds.add(timetable.id);
    }
  }

  Future<void> _loadSelectedTimetable(int index) async {
    if (isMyTimetableIndex(index) ||
        index < _firstSavedTimetableIndex ||
        index >= _timetables.length) {
      return;
    }
    final summaryIndex = index - _firstSavedTimetableIndex;
    if (summaryIndex >= _summaries.length) return;
    final summary = _summaries[summaryIndex];
    if (_loadedTimetableIds.contains(summary.id)) return;

    final semesterLoadRequestId = _loadRequestId;
    _isLoading = true;
    _loadFailed = false;
    _error = null;
    notifyListeners();
    try {
      final request = _pendingTimetableLoads.putIfAbsent(
        summary.id,
        () => _repository.fetchDetail(summary),
      );
      final timetable = await request;
      if (semesterLoadRequestId != _loadRequestId) return;
      final timetableIndex = _timetables.indexWhere(
        (candidate) => candidate.id == summary.id,
      );
      if (timetableIndex >= _firstSavedTimetableIndex) {
        _timetables[timetableIndex] = timetable;
        _loadedTimetableIds.add(summary.id);
      }
    } catch (exception) {
      if (semesterLoadRequestId == _loadRequestId) {
        _error = exception;
        _loadFailed = true;
      }
    } finally {
      _pendingTimetableLoads.remove(summary.id);
      if (semesterLoadRequestId == _loadRequestId &&
          _selectedTimetableIndex == index) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> shareTimetable(
    ShareType type,
    String language, {
    String? name,
  }) async {
    try {
      final lectures = List<Lecture>.of(currentTimetable.lectures);
      final customBlocks = List<CustomBlock>.of(currentTimetable.customBlocks);
      final semester = selectedSemester;
      final exportName =
          name ??
          (isMyTimetable
              ? (language == 'ko' ? '학사 시간표' : 'Academic Timetable')
              : _currentSummary.name.trim().isEmpty
              ? (language == 'ko' ? '이름 없음' : 'Untitled')
              : _currentSummary.name);
      final bytes = type == ShareType.image
          ? await TimetableExport.image(
              lectures: lectures,
              customBlocks: customBlocks,
              semester: semester,
              name: exportName,
              language: language,
            )
          : TimetableExport.calendar(
              lectures: lectures,
              customBlocks: customBlocks,
              semester: semester,
              name: exportName,
              language: language,
            );
      await _fileWriter(type, bytes);
      return true;
    } catch (exception) {
      _error = exception;
      notifyListeners();
      return false;
    }
  }
}
