#pragma once

inline bool isUmbrellaRequired(int precipitationProbability) {
    return precipitationProbability >= 30;
}
