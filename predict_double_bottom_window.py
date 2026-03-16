from __future__ import annotations

import argparse
import pickle
from pathlib import Path

import pandas as pd


def build_window_features(frame: pd.DataFrame, start_index: int, window_size: int) -> pd.DataFrame:
    window = frame.iloc[start_index : start_index + window_size].copy()
    if len(window) != window_size:
        raise ValueError("Requested window does not have enough rows.")

    closes = window["Close"].astype(float).to_numpy()
    volumes = window["Volume"].astype(float).to_numpy()
    min_close = closes.min()
    max_close = closes.max()
    close_range = max_close - min_close
    if close_range == 0:
        close_range = 1.0

    normalized = (closes - min_close) / close_range
    returns = pd.Series(closes).pct_change().dropna()
    first_half = closes[: (len(closes) + 1) // 2]
    second_half = closes[len(closes) // 2 :]
    first_half_min = first_half.min()
    second_half_min = second_half.min()
    symmetry_pct = abs(first_half_min - second_half_min) / max(first_half_min, second_half_min)

    row = {
        "best_pattern_score": 0.0,
        "min_close": float(min_close),
        "max_close": float(max_close),
        "close_range": float(max_close - min_close),
        "net_return_pct": float(((closes[-1] - closes[0]) / closes[0]) * 100),
        "drawdown_pct": float(((closes[0] - min_close) / closes[0]) * 100),
        "rebound_from_min_pct": float(((closes[-1] - min_close) / min_close) * 100),
        "half_min_symmetry_pct": float(symmetry_pct * 100),
        "return_volatility": float(returns.std(ddof=1) if len(returns) > 1 else 0.0),
        "avg_daily_return": float(returns.mean() if len(returns) > 0 else 0.0),
        "volume_trend_pct": float(((volumes[-1] - volumes[0]) / volumes[0]) * 100 if volumes[0] != 0 else 0.0),
    }

    for idx, value in enumerate(normalized):
        row[f"feat_close_{idx:02d}"] = float(round(value, 6))

    row["window_start_date"] = window.iloc[0]["Date"]
    row["window_end_date"] = window.iloc[-1]["Date"]
    return pd.DataFrame([row])


def load_market_csv(path: str) -> pd.DataFrame:
    raw = pd.read_csv(path, skiprows=3, names=["Date", "Close", "High", "Low", "Open", "Volume"])
    raw = raw.dropna(subset=["Date"]).copy()
    raw["Date"] = pd.to_datetime(raw["Date"])
    for col in ["Close", "High", "Low", "Open", "Volume"]:
        raw[col] = pd.to_numeric(raw[col], errors="coerce")
    return raw.dropna().reset_index(drop=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Predict whether a window is a double bottom.")
    parser.add_argument("--csv", default="bitcoin.csv")
    parser.add_argument("--model", default="double_bottom_classifier.pkl")
    parser.add_argument("--start-index", type=int, required=True)
    parser.add_argument("--window-size", type=int, default=50)
    args = parser.parse_args()

    frame = load_market_csv(args.csv)
    with open(args.model, "rb") as handle:
        artifact = pickle.load(handle)

    features = build_window_features(frame, args.start_index, args.window_size)
    model = artifact["model"]
    feature_columns = artifact["feature_columns"]
    features = features.reindex(columns=feature_columns, fill_value=0.0)

    probability = float(model.predict_proba(features)[0, 1])
    prediction = int(probability >= 0.5)
    window = frame.iloc[args.start_index : args.start_index + args.window_size]

    print(f"Window: {window.iloc[0]['Date'].date()} -> {window.iloc[-1]['Date'].date()}")
    print(f"Prediction: {prediction}")
    print(f"Double-bottom probability: {probability:.4f}")


if __name__ == "__main__":
    main()
