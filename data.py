import yfinance as yf

assets = {
    "apple": "AAPL",
    "bitcoin": "BTC-USD",
    "gold": "GC=F"
}

for name, ticker in assets.items():
    
    df = yf.download(
        ticker,
        start="2010-01-01",
        end="2025-01-01",
        interval="1d"
    )
    
    df.to_csv(f"{name}.csv")