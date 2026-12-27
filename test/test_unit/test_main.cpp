#include <unity.h>
#include "umbrella.h"

void setUp() {
}

void tearDown() {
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

    RUN_TEST(test_042_umbrella_not_required_at_0_percent);
    RUN_TEST(test_042_umbrella_not_required_at_29_percent);
    RUN_TEST(test_043_umbrella_required_at_30_percent);
    RUN_TEST(test_043_umbrella_required_at_100_percent);

    return UNITY_END();
}
