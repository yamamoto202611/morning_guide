#pragma once

// Both times are in minutes since midnight. An equal or earlier departure is tomorrow.
inline int calculateInitialRemainingMinutes(int currentTimeMinutes, int departureTimeMinutes) {
    const int minutesPerDay = 24 * 60;
    int remainingMinutes = departureTimeMinutes - currentTimeMinutes;
    if (remainingMinutes <= 0) {
        remainingMinutes += minutesPerDay;
    }
    return remainingMinutes;
}
