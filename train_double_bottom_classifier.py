from __future__ import annotations

import argparse
import json
import pickle
from pathlib import Path

import pandas as pd
from sklearn.compose import ColumnTransformer
from sklearn.ensemble import RandomForestClassifier
from sklearn.impute import SimpleImputer
from sklearn.metrics import classification_report, confusion_matrix, roc_auc_score
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler


FEATURE_PREFIX = "feat_close_"
META_COLUMNS = {
    "window_start_date",
    "window_end_date",
    "best_pattern_start_date",
    "best_pattern_end_date",
    "label",
}


def build_feature_list(frame: pd.DataFrame) -> list[str]:
    base_numeric = [
        "best_pattern_score",
        "min_close",
        "max_close",
        "close_range",
        "net_return_pct",
        "drawdown_pct",
        "rebound_from_min_pct",
        "half_min_symmetry_pct",
        "return_volatility",
        "avg_daily_return",
        "volume_trend_pct",
    ]
    shape_features = sorted(col for col in frame.columns if col.startswith(FEATURE_PREFIX))
    return [col for col in base_numeric if col in frame.columns] + shape_features


def main() -> None:
    parser = argparse.ArgumentParser(description="Train a double-bottom window classifier.")
    parser.add_argument("--input", default="double_bottom_training_windows.csv")
    parser.add_argument("--model-out", default="double_bottom_classifier.pkl")
    parser.add_argument("--metrics-out", default="double_bottom_classifier_metrics.json")
    parser.add_argument("--test-size", type=float, default=0.2)
    args = parser.parse_args()

    data = pd.read_csv(args.input)
    data["window_end_date"] = pd.to_datetime(data["window_end_date"])
    data = data.sort_values("window_end_date").reset_index(drop=True)

    feature_columns = build_feature_list(data)
    if not feature_columns:
        raise ValueError("No feature columns found in the training CSV.")

    split_index = int(len(data) * (1 - args.test_size))
    train = data.iloc[:split_index].copy()
    test = data.iloc[split_index:].copy()

    x_train = train[feature_columns]
    y_train = train["label"].astype(int)
    x_test = test[feature_columns]
    y_test = test["label"].astype(int)

    numeric_pipe = Pipeline(
        steps=[
            ("imputer", SimpleImputer(strategy="median")),
            ("scaler", StandardScaler()),
        ]
    )

    preprocessor = ColumnTransformer(
        transformers=[("num", numeric_pipe, feature_columns)],
        remainder="drop",
    )

    model = Pipeline(
        steps=[
            ("prep", preprocessor),
            (
                "clf",
                RandomForestClassifier(
                    n_estimators=300,
                    max_depth=10,
                    min_samples_leaf=4,
                    class_weight="balanced_subsample",
                    random_state=42,
                ),
            ),
        ]
    )

    model.fit(x_train, y_train)

    proba = model.predict_proba(x_test)[:, 1]
    preds = (proba >= 0.5).astype(int)

    metrics = {
        "train_rows": int(len(train)),
        "test_rows": int(len(test)),
        "positive_rate_train": float(y_train.mean()),
        "positive_rate_test": float(y_test.mean()),
        "roc_auc": float(roc_auc_score(y_test, proba)) if y_test.nunique() > 1 else None,
        "classification_report": classification_report(y_test, preds, output_dict=True, zero_division=0),
        "confusion_matrix": confusion_matrix(y_test, preds).tolist(),
        "feature_columns": feature_columns,
    }

    artifact = {
        "model": model,
        "feature_columns": feature_columns,
        "training_summary": {
            "rows": int(len(data)),
            "train_rows": int(len(train)),
            "test_rows": int(len(test)),
        },
    }

    with open(args.model_out, "wb") as handle:
        pickle.dump(artifact, handle)

    Path(args.metrics_out).write_text(json.dumps(metrics, indent=2), encoding="utf-8")

    print(f"Train rows: {len(train)}")
    print(f"Test rows: {len(test)}")
    print(f"ROC AUC: {metrics['roc_auc']}")
    print(f"Model artifact: {args.model_out}")
    print(f"Metrics JSON: {args.metrics_out}")


if __name__ == "__main__":
    main()
