#include <unity.h>
#include "remaining_time.h"
#include "umbrella.h"

void setUp() {
}

void tearDown() {
}

void test_021_initial_minutes_from_0829_to_0830() {
    TEST_ASSERT_EQUAL_INT(1, calculateInitialRemainingMinutes(8 * 60 + 29, 8 * 60 + 30));
}

void test_021_initial_minutes_from_0000_to_2359() {
    TEST_ASSERT_EQUAL_INT(1439, calculateInitialRemainingMinutes(0, 23 * 60 + 59));
}

void test_022_initial_minutes_from_0831_to_0830() {
    TEST_ASSERT_EQUAL_INT(1439, calculateInitialRemainingMinutes(8 * 60 + 31, 8 * 60 + 30));
}

void test_022_initial_minutes_from_2359_to_0000() {
    TEST_ASSERT_EQUAL_INT(1, calculateInitialRemainingMinutes(23 * 60 + 59, 0));
}

void test_023_initial_minutes_from_0000_to_0000() {
    TEST_ASSERT_EQUAL_INT(1440, calculateInitialRemainingMinutes(0, 0));
}

void test_023_initial_minutes_from_2359_to_2359() {
    TEST_ASSERT_EQUAL_INT(1440, calculateInitialRemainingMinutes(23 * 60 + 59, 23 * 60 + 59));
}

void test_042_umbrella_not_required_at_0_percent() {
    TEST_ASSERT_FALSE(isUmbrellaRequired(0));
}

void test_042_umbrella_not_required_at_29_percent() {
    TEST_ASSERT_FALSE(isUmbrellaRequired(29));
}

void test_043_umbrella_required_at_30_percent() {
    TEST_ASSERT_TRUE(isUmbrellaRequired(30));
}

void test_043_umbrella_required_at_100_percent() {
    TEST_ASSERT_TRUE(isUmbrellaRequired(100));
}

int main() {
    UNITY_BEGIN();

    RUN_TEST(test_021_initial_minutes_from_0829_to_0830);
    RUN_TEST(test_021_initial_minutes_from_0000_to_2359);
    RUN_TEST(test_022_initial_minutes_from_0831_to_0830);
    RUN_TEST(test_022_initial_minutes_from_2359_to_0000);
    RUN_TEST(test_023_initial_minutes_from_0000_to_0000);
    RUN_TEST(test_023_initial_minutes_from_2359_to_2359);

    RUN_TEST(test_042_umbrella_not_required_at_0_percent);
    RUN_TEST(test_042_umbrella_not_required_at_29_percent);
    RUN_TEST(test_043_umbrella_required_at_30_percent);
    RUN_TEST(test_043_umbrella_required_at_100_percent);

    return UNITY_END();
}
