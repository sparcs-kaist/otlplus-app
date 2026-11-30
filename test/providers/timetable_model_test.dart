import "dart:async";
import "dart:collection";

import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:otlplus/constants/enums.dart";
import "package:otlplus/models/classtime.dart";
import "package:otlplus/models/custom_block.dart";
import "package:otlplus/models/lecture.dart";
import "package:otlplus/models/semester.dart";
import "package:otlplus/models/time.dart";
import "package:otlplus/models/timetable.dart";
import "package:otlplus/models/user.dart";
import "package:otlplus/providers/timetable_model.dart";
import "package:otlplus/repositories/timetable_repository.dart";

class RepositoryItemsCall {
  const RepositoryItemsCall({
    required this.summary,
    required this.addedLectureIds,
    required this.addedCustomBlocks,
    required this.deletedLectureIds,
    required this.deletedCustomBlockIds,
    required this.updatedCustomBlocks,
  });
  final TimetableListItem summary;
  final List<int> addedLectureIds;
  final List<CustomBlock> addedCustomBlocks;
  final List<int> deletedLectureIds;
  final List<int> deletedCustomBlockIds;
  final List<CustomBlock> updatedCustomBlocks;
}

class FakeTimetableRepository extends TimetableRepository {
  FakeTimetableRepository() : super(Dio());

  final collections = Queue<TimetableCollection>();
  final fetchCalls = <(int, int)>[];
  final detailFetchCalls = <int>[];
  final myTimetableCalls = <(int, int)>[];
  Timetable myTimetable = Timetable(id: -1, lectures: <Lecture>[]);
  Completer<Timetable>? myTimetableCompleter;
  final createCalls =
      <
        ({int year, int semester, List<int> lectureIds, int? sourceTimetableId})
      >[];
  final updateCalls = <RepositoryItemsCall>[];
  final deleteCalls = <int>[];
  final lecturesById = <int, Lecture>{};
  final serverTimetables = <int, Timetable>{};
  final createdIds = Queue<int>();
  Object? fetchError;
  Object? createError;
  DioException? myTimetableError;
  Object? myTimetableParseError;
  DioException? collectionError;
  Object? collectionParseError;

  @override
  Future<Timetable> fetchMyTimetable(int year, int semester) {
    myTimetableCalls.add((year, semester));
    final error = myTimetableError;
    if (error != null) throw error;
    final parseError = myTimetableParseError;
    if (parseError != null) throw parseError;
    return myTimetableCompleter?.future ?? Future<Timetable>.value(myTimetable);
  }

  @override
  Future<TimetableCollection> fetchBySemester(int year, int semester) async {
    fetchCalls.add((year, semester));
    final fetchFailure = fetchError;
    if (fetchFailure != null) throw fetchFailure;
    final collectionFailure = collectionError;
    if (collectionFailure != null) throw collectionFailure;
    final collectionParseFailure = collectionParseError;
    if (collectionParseFailure != null) throw collectionParseFailure;
    return collections.removeFirst();
  }

  @override
  Future<Timetable> fetchDetail(TimetableListItem summary) async {
    detailFetchCalls.add(summary.id);
    return serverTimetables[summary.id]!;
  }

  @override
  Future<int> create({
    required int year,
    required int semester,
    List<int> lectureIds = const <int>[],
    int? sourceTimetableId,
  }) async {
    createCalls.add((
      year: year,
      semester: semester,
      lectureIds: List<int>.of(lectureIds),
      sourceTimetableId: sourceTimetableId,
    ));
    final error = createError;
    if (error != null) throw error;
    return createdIds.removeFirst();
  }

  @override
  Future<Timetable> updateItems({
    required TimetableListItem summary,
    List<int> addedLectureIds = const <int>[],
    List<CustomBlock> addedCustomBlocks = const <CustomBlock>[],
    List<int> deletedLectureIds = const <int>[],
    List<int> deletedCustomBlockIds = const <int>[],
    List<CustomBlock> updatedCustomBlocks = const <CustomBlock>[],
  }) async {
    updateCalls.add(
      RepositoryItemsCall(
        summary: summary,
        addedLectureIds: List<int>.of(addedLectureIds),
        addedCustomBlocks: List<CustomBlock>.of(addedCustomBlocks),
        deletedLectureIds: List<int>.of(deletedLectureIds),
        deletedCustomBlockIds: List<int>.of(deletedCustomBlockIds),
        updatedCustomBlocks: List<CustomBlock>.of(updatedCustomBlocks),
      ),
    );
    final current = serverTimetables[summary.id]!;
    final lectures = List<Lecture>.of(current.lectures)
      ..removeWhere((lecture) => deletedLectureIds.contains(lecture.id))
      ..addAll(addedLectureIds.map((id) => lecturesById[id]!));
    final customBlocks = List<CustomBlock>.of(current.customBlocks)
      ..removeWhere((block) => deletedCustomBlockIds.contains(block.id));
    for (final updated in updatedCustomBlocks) {
      final index = customBlocks.indexWhere((block) => block.id == updated.id);
      if (index >= 0) customBlocks[index] = updated;
    }
    var nextId = customBlocks.fold<int>(
      0,
      (maxId, block) => block.id > maxId ? block.id : maxId,
    );
    for (final added in addedCustomBlocks) {
      customBlocks.add(
        CustomBlock.fromJson(<String, dynamic>{
          "id": ++nextId,
          ...added.toPayload(),
        }),
      );
    }
    final updated = Timetable(
      id: summary.id,
      lectures: lectures,
      customBlocks: customBlocks,
    );
    serverTimetables[summary.id] = updated;
    return updated;
  }

  @override
  Future<void> delete(int id) async {
    deleteCalls.add(id);
    serverTimetables.remove(id);
  }
}

void main() {
  late FakeTimetableRepository repository;
  late TimetableModel model;
  late Lecture primaryLecture;
  late Lecture firstLecture;
  late Lecture secondLecture;
  late User user;
  late Semester semester;

  setUp(() {
    repository = FakeTimetableRepository();
    model = TimetableModel(repository: repository);
    primaryLecture = _lecture(5, day: 0, begin: 0, end: 1);
    firstLecture = _lecture(10, day: 1, begin: 2, end: 4);
    secondLecture = _lecture(11, day: 2, begin: 4, end: 6);
    user = _user();
    semester = Semester(
      year: 2026,
      semester: Season.fall.code,
      beginning: DateTime(2026, 8, 1),
      end: DateTime(2026, 12, 31),
    );
  });

  test(
    "unparseable saved timetable responses show an error without creating records",
    () async {
      repository.myTimetableParseError = const FormatException(
        "legacy lecture payload missing field",
      );
      repository.collectionParseError = TypeError();

      await model.loadSemesters(user: user, semesters: <Semester>[semester]);

      expect(model.loadFailed, isTrue);
      expect(model.isLoaded, isFalse);
      expect(repository.createCalls, isEmpty);
    },
  );

  test("an unrecognized semester code degrades instead of erroring", () async {
    final oddSemester = Semester(
      year: 2020,
      semester: 9,
      beginning: DateTime(2020, 3, 1),
      end: DateTime(2020, 6, 30),
    );
    repository.collections.add(
      TimetableCollection(
        summaries: <TimetableListItem>[_summary(7, order: 0)],
        timetables: <Timetable>[
          Timetable(id: 7, lectures: <Lecture>[firstLecture]),
        ],
      ),
    );

    await model.loadSemesters(user: user, semesters: <Semester>[oddSemester]);

    expect(
      model.loadFailed,
      isFalse,
      reason:
          "a semester code outside 1..4 must not throw during the "
          "semester switch; it should degrade to the read-only view",
    );
    expect(model.isLoaded, isTrue);
  });

  test(
    "load selects the current semester instead of the last semester",
    () async {
      final currentSemester = Semester(
        year: 2026,
        semester: Season.spring.code,
        beginning: DateTime(2026, 2, 1),
        end: DateTime(2026, 6, 30),
      );
      repository.collections.add(
        TimetableCollection(
          summaries: <TimetableListItem>[],
          timetables: <Timetable>[],
        ),
      );

      await model.loadSemesters(
        user: user,
        semesters: <Semester>[currentSemester, semester],
        currentSemester: Semester(
          year: currentSemester.year,
          semester: currentSemester.semester,
          beginning: currentSemester.beginning,
          end: currentSemester.end,
        ),
      );

      expect(model.selectedSemester, currentSemester);
      expect(repository.fetchCalls, <(int, int)>[
        (currentSemester.year, currentSemester.semester),
      ]);
    },
  );

  test("connection-level failures still surface the retry screen", () async {
    repository.myTimetableError = DioException(
      requestOptions: RequestOptions(path: "/api/v2/timetables/my-timetable"),
      type: DioExceptionType.connectionTimeout,
    );

    await model.loadSemesters(user: user, semesters: <Semester>[semester]);

    expect(
      model.loadFailed,
      isTrue,
      reason: "network outages keep the retry affordance",
    );
  });

  test(
    "saved timetable HTTP failures do not masquerade as an empty collection",
    () async {
      repository.myTimetableError = DioException(
        requestOptions: RequestOptions(path: "/api/v2/timetables/my-timetable"),
        response: Response<void>(
          requestOptions: RequestOptions(
            path: "/api/v2/timetables/my-timetable",
          ),
          statusCode: 404,
        ),
      );
      repository.collectionError = DioException(
        requestOptions: RequestOptions(path: "/api/v2/timetables"),
        response: Response<void>(
          requestOptions: RequestOptions(path: "/api/v2/timetables"),
          statusCode: 400,
        ),
      );

      await model.loadSemesters(user: user, semesters: <Semester>[semester]);

      expect(model.loadFailed, isTrue);
      expect(repository.createCalls, isEmpty);
    },
  );

  test("rejected auto-create degrades to my timetable only", () async {
    repository.myTimetable = Timetable(
      id: -1,
      lectures: <Lecture>[primaryLecture],
    );
    repository.collections.add(
      TimetableCollection(
        summaries: <TimetableListItem>[],
        timetables: <Timetable>[],
      ),
    );
    repository.createError = StateError("past semesters are locked");

    await model.loadSemesters(user: user, semesters: <Semester>[semester]);

    expect(
      model.loadFailed,
      isFalse,
      reason:
          "browsing a semester without saved timetables must not "
          "turn a rejected auto-create into a load-failure screen",
    );
    expect(model.isLoaded, isTrue);
    expect(model.timetables, hasLength(1));
    expect(model.currentTimetable.lectures, <Lecture>[primaryLecture]);
  });

  test("load fetches primary and editable timetables concurrently", () async {
    final firstSummary = _summary(7, order: 0);
    final secondSummary = _summary(8, order: 1);
    repository.myTimetableCompleter = Completer<Timetable>();
    repository.collections.add(
      TimetableCollection(
        summaries: <TimetableListItem>[firstSummary, secondSummary],
        timetables: <Timetable>[
          Timetable(id: 7, lectures: <Lecture>[firstLecture]),
          Timetable(id: 8, lectures: <Lecture>[secondLecture]),
        ],
      ),
    );

    final load = model.loadSemesters(
      user: user,
      semesters: <Semester>[semester],
    );
    await Future<void>.delayed(Duration.zero);

    expect(model.isLoading, isTrue);
    expect(repository.myTimetableCalls, <(int, int)>[(2026, Season.fall.code)]);
    expect(repository.fetchCalls, <(int, int)>[(2026, Season.fall.code)]);

    repository.myTimetableCompleter!.complete(
      Timetable(id: -1, lectures: <Lecture>[primaryLecture]),
    );
    await load;

    expect(model.isLoading, isFalse);
    expect(model.isLoaded, isTrue);
    expect(model.loadFailed, isFalse);
    expect(model.error, isNull);
    expect(model.summaries.map((summary) => summary.id), <int>[7, 8]);
    expect(model.timetables.map((timetable) => timetable.id), <int>[-1, 7, 8]);
    expect(model.currentTimetable.lectures, <Lecture>[primaryLecture]);
    expect(model.selectedIndex, 0);
  });

  test("load does not fetch saved timetable details until selected", () async {
    final firstSummary = _summary(7, order: 0);
    final secondSummary = _summary(8, order: 1);
    repository.serverTimetables.addAll(<int, Timetable>{
      7: Timetable(id: 7, lectures: <Lecture>[firstLecture]),
      8: Timetable(id: 8, lectures: <Lecture>[secondLecture]),
    });
    repository.collections.add(
      TimetableCollection(
        summaries: <TimetableListItem>[firstSummary, secondSummary],
        timetables: <Timetable>[
          Timetable(id: 7, lectures: const <Lecture>[]),
          Timetable(id: 8, lectures: const <Lecture>[]),
        ],
        loadedTimetableIds: const <int>{},
      ),
    );

    await model.loadSemesters(user: user, semesters: <Semester>[semester]);

    expect(repository.detailFetchCalls, isEmpty);
    expect(model.currentTimetable.id, -1);

    model.setIndex(2);
    await Future<void>.delayed(Duration.zero);

    expect(repository.detailFetchCalls, <int>[8]);
    expect(model.currentTimetable.id, 8);
    expect(model.currentTimetable.lectures, <Lecture>[secondLecture]);
  });

  test(
    "loading and retrying an empty semester never creates a timetable",
    () async {
      for (var i = 0; i < 2; i++) {
        repository.collections.add(
          TimetableCollection(summaries: [], timetables: []),
        );
      }
      await model.loadSemesters(user: user, semesters: [semester]);
      await model.retryLoad();
      expect(repository.createCalls, isEmpty);
      expect(repository.fetchCalls, hasLength(2));
      expect(model.timetables.map((timetable) => timetable.id), [-1]);
      expect(model.isLoaded, isTrue);
    },
  );

  test(
    "load exposes an explicit error and leaves no invalid selection",
    () async {
      final failure = StateError("load failed");
      repository.fetchError = failure;

      await model.loadSemesters(user: user, semesters: <Semester>[semester]);

      expect(model.isLoading, isFalse);
      expect(model.isLoaded, isFalse);
      expect(model.loadFailed, isTrue);
      expect(model.error, same(failure));
      expect(model.timetables, isEmpty);
      expect(model.selectedIndex, 0);
    },
  );

  test("add patches and replaces the selected timetable detail", () async {
    await _loadOneServerTimetable(
      model,
      repository,
      user,
      semester,
      lectures: <Lecture>[firstLecture],
    );
    repository.lecturesById[secondLecture.id] = secondLecture;
    model.setIndex(1);

    final result = await model.addLecture(lecture: secondLecture);

    expect(result, TimetableAddResult.added);
    expect(repository.updateCalls, hasLength(1));
    expect(repository.updateCalls.single.summary.id, 7);
    expect(repository.updateCalls.single.addedLectureIds, <int>[
      secondLecture.id,
    ]);
    expect(repository.updateCalls.single.deletedLectureIds, isEmpty);
    expect(model.currentTimetable.lectures, <Lecture>[
      firstLecture,
      secondLecture,
    ]);
  });

  test("remove patches and replaces the selected timetable detail", () async {
    await _loadOneServerTimetable(
      model,
      repository,
      user,
      semester,
      lectures: <Lecture>[firstLecture, secondLecture],
    );
    model.setIndex(1);

    expect(await model.removeLecture(lecture: firstLecture), isTrue);

    expect(repository.updateCalls, hasLength(1));
    expect(repository.updateCalls.single.summary.id, 7);
    expect(repository.updateCalls.single.addedLectureIds, isEmpty);
    expect(repository.updateCalls.single.deletedLectureIds, <int>[
      firstLecture.id,
    ]);
    expect(model.currentTimetable.lectures, <Lecture>[secondLecture]);
  });

  test(
    "overlap returns a typed result without mutating the repository",
    () async {
      final overlapping = _lecture(12, day: 1, begin: 3, end: 5);
      await _loadOneServerTimetable(
        model,
        repository,
        user,
        semester,
        lectures: <Lecture>[firstLecture],
      );
      model.setIndex(1);

      final result = await model.addLecture(lecture: overlapping);

      expect(result, TimetableAddResult.overlap);
      expect(model.overlappingLectures(overlapping), <Lecture>[firstLecture]);
      expect(repository.updateCalls, isEmpty);
      expect(model.currentTimetable.lectures, <Lecture>[firstLecture]);
    },
  );

  test("confirmed overlap removes conflicts before adding", () async {
    final overlapping = _lecture(12, day: 1, begin: 3, end: 5);
    await _loadOneServerTimetable(
      model,
      repository,
      user,
      semester,
      lectures: <Lecture>[firstLecture, secondLecture],
    );
    repository.lecturesById[overlapping.id] = overlapping;
    model.setIndex(1);

    final result = await model.addLecture(
      lecture: overlapping,
      replaceOverlaps: true,
    );

    expect(result, TimetableAddResult.added);
    expect(repository.updateCalls, hasLength(1));
    expect(repository.updateCalls.single.deletedLectureIds, <int>[
      firstLecture.id,
    ]);
    expect(repository.updateCalls.single.addedLectureIds, <int>[
      overlapping.id,
    ]);
    expect(model.currentTimetable.lectures, <Lecture>[
      secondLecture,
      overlapping,
    ]);
  });

  test("create refetches and selects the created timetable by id", () async {
    final existingSummary = _summary(1, order: 0);
    final createdSummary = _summary(9, order: 1);
    repository.createdIds.add(9);
    repository.collections
      ..add(
        TimetableCollection(
          summaries: <TimetableListItem>[existingSummary],
          timetables: <Timetable>[Timetable(id: 1, lectures: <Lecture>[])],
        ),
      )
      ..add(
        TimetableCollection(
          summaries: <TimetableListItem>[existingSummary, createdSummary],
          timetables: <Timetable>[
            Timetable(id: 1, lectures: <Lecture>[]),
            Timetable(id: 9, lectures: <Lecture>[firstLecture]),
          ],
        ),
      );
    await model.loadSemesters(user: user, semesters: <Semester>[semester]);

    expect(
      await model.createTimetable(lectures: <Lecture>[firstLecture]),
      isTrue,
    );

    expect(repository.createCalls.single.lectureIds, <int>[firstLecture.id]);
    expect(repository.fetchCalls, hasLength(2));
    expect(model.timetables.map((timetable) => timetable.id), <int>[-1, 1, 9]);
    expect(model.currentTimetable.id, 9);
    expect(model.selectedIndex, 2);
  });

  test(
    "my timetable clone adds custom blocks with grouped items patch",
    () async {
      const block = CustomBlock(
        name: "Study",
        place: "Library",
        day: 0,
        begin: 600,
        end: 660,
      );
      final existingSummary = _summary(1, order: 0);
      final createdSummary = _summary(9, order: 1);
      repository.createdIds.add(9);
      repository.serverTimetables[9] = Timetable(
        id: 9,
        lectures: <Lecture>[firstLecture],
      );
      repository.collections
        ..add(
          TimetableCollection(
            summaries: <TimetableListItem>[existingSummary],
            timetables: <Timetable>[Timetable(id: 1, lectures: <Lecture>[])],
          ),
        )
        ..add(
          TimetableCollection(
            summaries: <TimetableListItem>[existingSummary, createdSummary],
            timetables: <Timetable>[
              Timetable(id: 1, lectures: <Lecture>[]),
              Timetable(id: 9, lectures: <Lecture>[]),
            ],
            loadedTimetableIds: const <int>{},
          ),
        );
      await model.loadSemesters(user: user, semesters: <Semester>[semester]);

      expect(
        await model.createTimetable(
          lectures: <Lecture>[firstLecture],
          customBlocks: const <CustomBlock>[block],
        ),
        isTrue,
      );

      expect(repository.createCalls.single.lectureIds, <int>[firstLecture.id]);
      expect(repository.updateCalls, hasLength(1));
      expect(repository.updateCalls.single.summary.id, 9);
      expect(repository.updateCalls.single.addedCustomBlocks, <CustomBlock>[
        block,
      ]);
      expect(model.currentTimetable.customBlocks.single.name, "Study");
    },
  );

  test("saved timetable clone forwards sourceTimetableId", () async {
    final sourceSummary = _summary(7, order: 0);
    final copiedSummary = _summary(9, order: 1);
    repository.createdIds.add(9);
    repository.collections
      ..add(
        TimetableCollection(
          summaries: <TimetableListItem>[sourceSummary],
          timetables: <Timetable>[
            Timetable(id: 7, lectures: <Lecture>[firstLecture]),
          ],
        ),
      )
      ..add(
        TimetableCollection(
          summaries: <TimetableListItem>[sourceSummary, copiedSummary],
          timetables: <Timetable>[
            Timetable(id: 7, lectures: <Lecture>[firstLecture]),
            Timetable(id: 9, lectures: <Lecture>[firstLecture]),
          ],
        ),
      );
    await model.loadSemesters(user: user, semesters: <Semester>[semester]);

    expect(await model.createTimetable(sourceTimetableId: 7), isTrue);

    expect(repository.createCalls.single.lectureIds, isEmpty);
    expect(repository.createCalls.single.sourceTimetableId, 7);
    expect(model.currentTimetable.id, 9);
  });

  test(
    "first user-created timetable is editable and deletable at index 1",
    () async {
      final firstSummary = _summary(7, order: 0);
      final secondSummary = _summary(8, order: 1);
      repository.collections.add(
        TimetableCollection(
          summaries: <TimetableListItem>[firstSummary, secondSummary],
          timetables: <Timetable>[
            Timetable(id: 7, lectures: <Lecture>[firstLecture]),
            Timetable(id: 8, lectures: <Lecture>[secondLecture]),
          ],
        ),
      );
      repository.serverTimetables[7] = Timetable(
        id: 7,
        lectures: <Lecture>[firstLecture],
      );
      await model.loadSemesters(user: user, semesters: <Semester>[semester]);
      model.setIndex(1);

      expect(await model.deleteTimetable(), isTrue);

      expect(repository.deleteCalls, <int>[7]);
      expect(model.summaries.map((summary) => summary.id), <int>[8]);
      expect(model.timetables.map((timetable) => timetable.id), <int>[-1, 8]);
      expect(model.selectedIndex, 0);
      expect(model.currentTimetable.id, -1);
    },
  );

  test(
    "reload keeps an editable selection valid after server reorder",
    () async {
      await _loadOneServerTimetable(
        model,
        repository,
        user,
        semester,
        lectures: <Lecture>[],
      );
      model.setIndex(1);
      final reorderedSummary = _summary(8, order: 0);
      repository.collections.add(
        TimetableCollection(
          summaries: <TimetableListItem>[reorderedSummary],
          timetables: <Timetable>[Timetable(id: 8, lectures: <Lecture>[])],
        ),
      );

      await model.loadSemesters(user: user, semesters: <Semester>[semester]);

      expect(model.selectedIndex, 1);
      expect(model.currentTimetable.id, 8);
    },
  );

  test("invalid selected indices are ignored", () async {
    await _loadOneServerTimetable(
      model,
      repository,
      user,
      semester,
      lectures: <Lecture>[],
    );

    model.setIndex(-1);
    expect(model.selectedIndex, 0);
    model.setIndex(2);
    expect(model.selectedIndex, 0);
  });
}

Future<void> _loadOneServerTimetable(
  TimetableModel model,
  FakeTimetableRepository repository,
  User user,
  Semester semester, {
  required List<Lecture> lectures,
}) async {
  final editableSummary = _summary(7, order: 0);
  final editableTimetable = Timetable(
    id: 7,
    lectures: List<Lecture>.of(lectures),
  );
  repository.serverTimetables[7] = editableTimetable;
  for (final lecture in lectures) {
    repository.lecturesById[lecture.id] = lecture;
  }
  repository.collections.add(
    TimetableCollection(
      summaries: <TimetableListItem>[editableSummary],
      timetables: <Timetable>[editableTimetable],
    ),
  );
  await model.loadSemesters(user: user, semesters: <Semester>[semester]);
}

TimetableListItem _summary(int id, {required int order}) {
  return TimetableListItem(
    id: id,
    name: "시간표 $id",
    year: 2026,
    semester: Season.fall.code,
    timeTableOrder: order,
  );
}

User _user() {
  return User(
    id: 42,
    email: "test@example.com",
    studentId: "20260001",
    firstName: "Test",
    lastName: "User",
    majors: [],
    departments: [],
    myTimetableLectures: <Lecture>[],
    reviewWritableLectures: <Lecture>[],
    reviews: [],
  );
}

Lecture _lecture(
  int id, {
  required int day,
  required int begin,
  required int end,
}) {
  return Lecture(
    id: id,
    title: "강의 $id",
    titleEn: "Lecture $id",
    course: id,
    oldCode: "CS$id",
    classNo: "A",
    year: 2026,
    semester: Season.fall.code,
    code: "CS$id",
    department: 1,
    departmentCode: "CS",
    departmentName: "전산학부",
    departmentNameEn: "School of Computing",
    type: "전공선택",
    typeEn: "Major Elective",
    typeIdx: 3,
    limit: 10,
    numPeople: 5,
    isEnglish: false,
    credit: 3,
    creditAu: 0,
    commonTitle: "강의 $id",
    commonTitleEn: "Lecture $id",
    classTitle: "",
    classTitleEn: "",
    reviewTotalWeight: 0,
    professors: [],
    grade: 0,
    load: 0,
    speech: 0,
    classtimes: <Classtime>[
      Classtime(
        buildingCode: "E3",
        classroom: "강의실",
        classroomEn: "Classroom",
        classroomShort: "E3",
        classroomShortEn: "E3",
        roomName: "101",
        day: Weekday.fromCode(day),
        begin: begin,
        end: end,
      ),
    ],
    examtimes: [],
  );
}
