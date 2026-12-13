import { LookThroughFlow } from '../../services/portfolio';

// The public demo portfolio's look-through flow (GET /portfolios/:id/look_through_flow),
// captured December 2026 for the landing page. USD; the chart shows percentages.
const demoFlow: LookThroughFlow = {
  "total_value": 88042,
  "other_count": 1669,
  "sources": [
    {
      "id": "etf:715",
      "label": "EUNL",
      "name": "iShares Core MSCI World UCITS ETF",
      "kind": "etf",
      "value": 41958
    },
    {
      "id": "etf:668",
      "label": "QDVE",
      "name": "iShares S&P 500 Information Technology Sector UCITS ETF",
      "kind": "etf",
      "value": 9494
    },
    {
      "id": "etf:720",
      "label": "EXXT",
      "name": "iShares NASDAQ-100\u00ae UCITS ETF (DE)",
      "kind": "etf",
      "value": 8090
    },
    {
      "id": "etf:686",
      "label": "IUSQ",
      "name": "iShares MSCI ACWI UCITS ETF",
      "kind": "etf",
      "value": 6009
    },
    {
      "id": "stock:AAPL",
      "label": "AAPL",
      "name": "APPLE INC",
      "kind": "stock",
      "value": 7010
    },
    {
      "id": "stock:NVDA",
      "label": "NVDA",
      "name": "NVIDIA CORP",
      "kind": "stock",
      "value": 5994
    },
    {
      "id": "stock:MSFT",
      "label": "MSFT",
      "name": "MICROSOFT CORPORATION",
      "kind": "stock",
      "value": 5499
    },
    {
      "id": "stock:AMZN",
      "label": "AMZN",
      "name": "AMAZON.COM INC FRN",
      "kind": "stock",
      "value": 3988
    }
  ],
  "targets": [
    {
      "id": "AAPL",
      "label": "AAPL",
      "name": "APPLE INC",
      "value": 12904,
      "direct_value": 7010,
      "positions": 5
    },
    {
      "id": "NVDA",
      "label": "NVDA",
      "name": "NVIDIA CORP",
      "value": 10007,
      "direct_value": 5994,
      "positions": 5
    },
    {
      "id": "MSFT",
      "label": "MSFT",
      "name": "MICROSOFT CORPORATION",
      "value": 9549,
      "direct_value": 5499,
      "positions": 5
    },
    {
      "id": "AMZN",
      "label": "AMZN",
      "name": "AMAZON.COM INC FRN",
      "value": 5676,
      "direct_value": 3988,
      "positions": 4
    },
    {
      "id": "AVGO",
      "label": "AVGO",
      "name": "BROADCOM INC",
      "value": 1593,
      "direct_value": 0,
      "positions": 4
    },
    {
      "id": "OTHER",
      "label": "Other",
      "name": null,
      "value": 48315,
      "direct_value": 0,
      "positions": 4
    }
  ],
  "links": [
    {
      "source": "etf:715",
      "target": "AAPL",
      "value": 2564
    },
    {
      "source": "etf:715",
      "target": "MSFT",
      "value": 1697
    },
    {
      "source": "etf:715",
      "target": "NVDA",
      "value": 1685
    },
    {
      "source": "etf:715",
      "target": "AMZN",
      "value": 1162
    },
    {
      "source": "etf:715",
      "target": "AVGO",
      "value": 668
    },
    {
      "source": "etf:686",
      "target": "AAPL",
      "value": 328
    },
    {
      "source": "etf:686",
      "target": "MSFT",
      "value": 217
    },
    {
      "source": "etf:686",
      "target": "NVDA",
      "value": 215
    },
    {
      "source": "etf:686",
      "target": "AMZN",
      "value": 149
    },
    {
      "source": "etf:686",
      "target": "AVGO",
      "value": 85
    },
    {
      "source": "etf:668",
      "target": "AAPL",
      "value": 2259
    },
    {
      "source": "etf:668",
      "target": "MSFT",
      "value": 1615
    },
    {
      "source": "etf:668",
      "target": "NVDA",
      "value": 1597
    },
    {
      "source": "etf:668",
      "target": "AVGO",
      "value": 635
    },
    {
      "source": "etf:720",
      "target": "AAPL",
      "value": 743
    },
    {
      "source": "etf:720",
      "target": "MSFT",
      "value": 521
    },
    {
      "source": "etf:720",
      "target": "NVDA",
      "value": 516
    },
    {
      "source": "etf:720",
      "target": "AMZN",
      "value": 378
    },
    {
      "source": "etf:720",
      "target": "AVGO",
      "value": 205
    },
    {
      "source": "stock:AAPL",
      "target": "AAPL",
      "value": 7010
    },
    {
      "source": "stock:MSFT",
      "target": "MSFT",
      "value": 5499
    },
    {
      "source": "stock:NVDA",
      "target": "NVDA",
      "value": 5994
    },
    {
      "source": "stock:AMZN",
      "target": "AMZN",
      "value": 3988
    },
    {
      "source": "etf:715",
      "target": "OTHER",
      "value": 34185
    },
    {
      "source": "etf:686",
      "target": "OTHER",
      "value": 5016
    },
    {
      "source": "etf:668",
      "target": "OTHER",
      "value": 3388
    },
    {
      "source": "etf:720",
      "target": "OTHER",
      "value": 5727
    }
  ]
};

export default demoFlow;
