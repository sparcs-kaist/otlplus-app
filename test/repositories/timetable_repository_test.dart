import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:otlplus/constants/url.dart";
import "package:otlplus/models/custom_block.dart";
import "package:otlplus/models/timetable.dart";
import "package:otlplus/repositories/timetable_repository.dart";

import "../utils/fake_http.dart";

class CapturingHttpAdapter extends FakeHttpAdapter {
  CapturingHttpAdapter({this.detailDelay = Duration.zero});

  final Duration detailDelay;
  final List<RequestOptions> requests = <RequestOptions>[];
  int activeDetailRequests = 0;
  int maxActiveDetailRequests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final isDetailRequest =
        options.method == "GET" &&
        options.uri.path.startsWith("/$API_V2_TIMETABLES_URL/");
    if (!isDetailRequest || detailDelay == Duration.zero) {
      return super.fetch(options, requestStream, cancelFuture);
    }

    activeDetailRequests++;
    if (activeDetailRequests > maxActiveDetailRequests) {
      maxActiveDetailRequests = activeDetailRequests;
    }
    try {
      await Future<void>.delayed(detailDelay);
      return await super.fetch(options, requestStream, cancelFuture);
    } finally {
      activeDetailRequests--;
    }
  }
}

void main() {
  late CapturingHttpAdapter adapter;
  late TimetableRepository repository;
  late Map<String, dynamic> listFixture;
  late Map<String, dynamic> detailFixture;

  setUp(() async {
    listFixture =
        jsonDecode(
              await File(
                "test/fixtures/v2/timetables_list.json",
              ).readAsString(),
            )
            as Map<String, dynamic>;
    detailFixture =
        jsonDecode(
              await File(
                "test/fixtures/v2/timetable_detail.json",
              ).readAsString(),
            )
            as Map<String, dynamic>;
    adapter = CapturingHttpAdapter();
    final dio = Dio(BaseOptions(baseUrl: "http://test/"))
      ..httpClientAdapter = adapter;
    repository = TimetableRepository(dio);
  });

  group("TimetableRepository.fetchBySemester", () {
    test("loads ten unnamed 2025 timetable summaries with one GET", () async {
      final summaries = List.generate(
        10,
        (index) => <String, dynamic>{
          "id": index + 1,
          "name": "",
          "year": 2025,
          "semester": 1,
          "timeTableOrder": index,
        },
      );
      adapter.register("GET", "/$API_V2_TIMETABLES_URL?semester=1&year=2025", {
        "timetables": summaries,
      });
      final result = await repository.fetchBySemester(2025, 1);
      expect(result.summaries, hasLength(10));
      expect(result.timetables, hasLength(10));
      expect(result.loadedTimetableIds, isEmpty);
      expect(
        result.timetables.map((timetable) => timetable.id),
        List<int>.generate(10, (index) => index + 1),
      );
      expect(
        result.timetables.expand((timetable) => timetable.lectures),
        isEmpty,
      );
      expect(
        result.summaries.map((summary) => summary.name),
        everyElement(isEmpty),
      );
      expect(
        adapter.requests.map((request) => request.method),
        everyElement("GET"),
      );
      expect(adapter.requests, hasLength(1));
    });

    test("preserves summary order without fetching details", () async {
      final firstSummary = Map<String, dynamic>.from(
        (listFixture["timetables"] as List<dynamic>).single
            as Map<String, dynamic>,
      )..addAll(<String, dynamic>{"id": 7, "name": "첫 시간표"});
      final secondSummary = <String, dynamic>{
        ...firstSummary,
        "id": 3,
        "name": "둘째 시간표",
        "timeTableOrder": 1,
      };
      final listResponse = <String, dynamic>{
        "timetables": <Map<String, dynamic>>[firstSummary, secondSummary],
      };
      adapter.register(
        "GET",
        "/$API_V2_TIMETABLES_URL?semester=3&year=2026",
        listResponse,
      );
      final collection = await repository.fetchBySemester(2026, 3);

      expect(collection.summaries.map((summary) => summary.id), <int>[7, 3]);
      expect(
        collection.summaries.map((summary) => summary.timeTableOrder),
        <int>[0, 1],
      );
      expect(collection.timetables.map((timetable) => timetable.id), <int>[
        7,
        3,
      ]);
      expect(collection.loadedTimetableIds, isEmpty);
      expect(adapter.requests, hasLength(1));
      expect(
        adapter.requests.map((request) => request.uri.path).toList(),
        <String>["/$API_V2_TIMETABLES_URL"],
      );
      expect(adapter.requests.first.queryParameters, <String, dynamic>{
        "year": 2026,
        "semester": 3,
      });
    });

    test("does not request details when the summary list is empty", () async {
      adapter.register(
        "GET",
        "/$API_V2_TIMETABLES_URL?semester=3&year=2026",
        <String, dynamic>{"timetables": <dynamic>[]},
      );

      final collection = await repository.fetchBySemester(2026, 3);

      expect(collection.summaries, isEmpty);
      expect(collection.timetables, isEmpty);
      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.uri.path, "/$API_V2_TIMETABLES_URL");
    });

    test(
      "strictly rejects an invalid summary before requesting details",
      () async {
        adapter.register(
          "GET",
          "/$API_V2_TIMETABLES_URL?semester=3&year=2026",
          <String, dynamic>{
            "timetables": <Map<String, dynamic>>[
              <String, dynamic>{
                ...(listFixture["timetables"] as List<dynamic>).single
                    as Map<String, dynamic>,
                "id": "1",
              },
            ],
          },
        );

        await expectLater(
          repository.fetchBySemester(2026, 3),
          throwsA(isA<TypeError>()),
        );
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.uri.path, "/$API_V2_TIMETABLES_URL");
      },
    );

    test("validates year and semester before HTTP", () async {
      await expectLater(repository.fetchBySemester(0, 3), throwsArgumentError);
      await expectLater(
        repository.fetchBySemester(2026, 0),
        throwsArgumentError,
      );
      await expectLater(
        repository.fetchBySemester(2026, 5),
        throwsArgumentError,
      );

      expect(adapter.requests, isEmpty);
    });
  });

  test(
    'fetchDetail reads lectures and customBlocks from items endpoint',
    () async {
      final summary = TimetableListItem.fromV2Json(
        (listFixture['timetables'] as List<dynamic>).single
            as Map<String, dynamic>,
      );
      final id = summary.id;
      adapter.register('GET', '/$API_V2_TIMETABLES_URL/$id/items', {
        ...detailFixture,
        'customBlocks': [
          {
            'id': 12,
            'block_name': 'Study',
            'place': '',
            'day': 0,
            'begin': 600,
            'end': 660,
            'times': [
              {'day': 0, 'begin': 600, 'end': 660},
              {'day': 6, 'begin': 0, 'end': 60},
            ],
          },
        ],
      });
      final result = await repository.fetchDetail(summary);
      expect(result.customBlocks.single.occurrences, hasLength(2));
      expect(adapter.requests, hasLength(1));
    },
  );

  group("TimetableRepository.fetchMyTimetable", () {
    test("uses the dedicated endpoint and supplied semester context", () async {
      adapter.register(
        "GET",
        "/$API_V2_MY_TIMETABLE_URL?semester=3&year=2026",
        detailFixture,
      );

      final timetable = await repository.fetchMyTimetable(2026, 3);

      expect(timetable.id, anyOf(0, -1));
      expect(timetable.lectures.single.id, 1921750);
      expect(timetable.lectures.single.year, 2026);
      expect(timetable.lectures.single.semester, 3);
      expect(adapter.requests, hasLength(1));
      final request = adapter.requests.single;
      expect(request.method, "GET");
      expect(request.uri.path, "/$API_V2_MY_TIMETABLE_URL");
      expect(request.queryParameters, <String, dynamic>{
        "year": 2026,
        "semester": 3,
      });
    });

    test("validates year and semester before HTTP", () async {
      await expectLater(repository.fetchMyTimetable(0, 3), throwsArgumentError);
      await expectLater(
        repository.fetchMyTimetable(2026, 0),
        throwsArgumentError,
      );
      await expectLater(
        repository.fetchMyTimetable(2026, 5),
        throwsArgumentError,
      );

      expect(adapter.requests, isEmpty);
    });
  });

  test("create posts lectureIds without the legacy lectures key", () async {
    adapter.register("POST", "/$API_V2_TIMETABLES_URL", <String, dynamic>{
      "id": 9,
    });

    final id = await repository.create(
      year: 2026,
      semester: 3,
      lectureIds: <int>[1921750, 1921751],
    );

    expect(id, 9);
    expect(adapter.requests, hasLength(1));
    final request = adapter.requests.single;
    expect(request.method, "POST");
    expect(request.uri.path, "/$API_V2_TIMETABLES_URL");
    expect(request.queryParameters, isEmpty);
    expect(request.data, <String, dynamic>{
      "year": 2026,
      "semester": 3,
      "lectureIds": <int>[1921750, 1921751],
    });
    expect(request.data as Map<String, dynamic>, isNot(contains("lectures")));
  });

  test("create rejects a non-positive response id", () async {
    adapter.register("POST", "/$API_V2_TIMETABLES_URL", <String, dynamic>{
      "id": 0,
    });

    await expectLater(
      repository.create(year: 2026, semester: 3, lectureIds: <int>[]),
      throwsA(isA<FormatException>()),
    );

    expect(adapter.requests, hasLength(1));
  });

  test("create clones a saved timetable with sourceTimetableId", () async {
    adapter.register("POST", "/$API_V2_TIMETABLES_URL", <String, dynamic>{
      "id": 10,
    });

    expect(
      await repository.create(year: 2026, semester: 3, sourceTimetableId: 7),
      10,
    );
    expect(adapter.requests.single.data, <String, dynamic>{
      "year": 2026,
      "semester": 3,
      "sourceTimetableId": 7,
    });
  });

  test(
    "updateItems sends grouped edits and uses the returned detail",
    () async {
      const summary = TimetableListItem(
        id: 7,
        name: "첫 시간표",
        year: 2026,
        semester: 3,
        timeTableOrder: 0,
      );
      final path = API_V2_TIMETABLE_ITEMS_URL.replaceFirst("{id}", "7");
      adapter.register("PATCH", "/$path", detailFixture);
      const addedBlock = CustomBlock(
        name: "Study",
        place: "Library",
        day: 0,
        begin: 600,
        end: 660,
      );
      const updatedBlock = CustomBlock(
        id: 12,
        name: "Project",
        place: "Lab",
        day: 1,
        begin: 720,
        end: 780,
      );

      final timetable = await repository.updateItems(
        summary: summary,
        addedLectureIds: const <int>[1921750],
        addedCustomBlocks: const <CustomBlock>[addedBlock],
        deletedLectureIds: const <int>[1921751],
        deletedCustomBlockIds: const <int>[11],
        updatedCustomBlocks: const <CustomBlock>[updatedBlock],
      );

      expect(timetable.id, summary.id);
      expect(timetable.lectures.single.id, 1921750);
      expect(adapter.requests, hasLength(1));
      expect(adapter.requests.single.method, "PATCH");
      expect(adapter.requests.single.uri.path, "/$path");
      expect(adapter.requests.single.data, <String, dynamic>{
        "adds": <String, dynamic>{
          "lectureIds": <int>[1921750],
          "customBlocks": <Map<String, dynamic>>[addedBlock.toCreatePayload()],
        },
        "deletes": <String, dynamic>{
          "lectureIds": <int>[1921751],
          "customBlockIds": <int>[11],
        },
        "updates": <String, dynamic>{
          "customBlocks": <Map<String, dynamic>>[
            <String, dynamic>{"id": 12, ...updatedBlock.toPayload()},
          ],
        },
      });
    },
  );

  test("delete sends the timetable id in the v2 collection body", () async {
    adapter.register("DELETE", "/$API_V2_TIMETABLES_URL", <String, dynamic>{
      "message": "deleted",
    });

    await repository.delete(7);

    expect(adapter.requests, hasLength(1));
    final request = adapter.requests.single;
    expect(request.method, "DELETE");
    expect(request.uri.path, "/$API_V2_TIMETABLES_URL");
    expect(request.queryParameters, isEmpty);
    expect(request.data, <String, dynamic>{"id": 7});
  });

  test(
    "create validates year, semester, and lecture ids before HTTP",
    () async {
      await expectLater(
        repository.create(year: 0, semester: 3, lectureIds: <int>[]),
        throwsArgumentError,
      );
      await expectLater(
        repository.create(year: 2026, semester: 0, lectureIds: <int>[]),
        throwsArgumentError,
      );
      await expectLater(
        repository.create(year: 2026, semester: 5, lectureIds: <int>[]),
        throwsArgumentError,
      );
      await expectLater(
        repository.create(year: 2026, semester: 3, lectureIds: <int>[0]),
        throwsArgumentError,
      );
      expect(adapter.requests, isEmpty);
    },
  );
}
