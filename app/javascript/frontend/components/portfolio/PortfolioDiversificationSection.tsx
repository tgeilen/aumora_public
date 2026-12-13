import React from 'react';
import { PieChart, Pie, Cell, ResponsiveContainer, Tooltip, Legend } from 'recharts';
import { CHART_COLORS, useIsMobile } from '../../utils/chartHelpers';
import ChartContainer from '../ui/ChartContainer';

interface DiversificationData {
  name: string;
  value: number;
  isOthers?: boolean;
}

interface PortfolioDiversificationSectionProps {
  top5IndustryData: DiversificationData[];
  top5CountryData: DiversificationData[];
  holdingsBreakdownLoading: boolean;
}

const CustomTooltip = ({ active, payload }: any) => {
  if (!active || !payload?.length) return null;
  return (
    <div style={{
      backgroundColor: 'white',
      border: '1px solid #f4f4f5',
      borderRadius: '8px',
      padding: '8px 12px',
      boxShadow: '0 4px 12px rgba(0,0,0,0.08)',
      fontSize: '0.8rem',
    }}>
      <div style={{ fontWeight: 600, color: '#18181b', marginBottom: '2px' }}>{payload[0].name}</div>
      <div style={{ color: '#71717a' }}>{((payload[0].value as number) * 100).toFixed(2)}%</div>
    </div>
  );
};

const PortfolioDiversificationSection: React.FC<PortfolioDiversificationSectionProps> = ({
  top5IndustryData,
  top5CountryData,
  holdingsBreakdownLoading
}) => {
  const isMobile = useIsMobile();

  const legendConfig = isMobile ? null : {
    layout: 'horizontal' as const,
    wrapperStyle: { paddingTop: '12px', fontSize: '12px', color: '#71717a' },
  };

  const legendFormatter = (value: string, entry: any) => {
    const pct = (entry.payload.value * 100).toFixed(1);
    return <span style={{ color: '#52525b', fontSize: '12px' }}>{value} ({pct}%)</span>;
  };

  return (
    <div className="row g-3 mb-4">
      {/* Industry breakdown chart */}
      <div className="col-12 col-lg-6">
        <div className="card card-forest h-100">
          <div className="card-body">
            <div className="section-label mb-3">Industry Breakdown</div>
            {!holdingsBreakdownLoading && top5IndustryData.length > 0 ? (
              <ChartContainer size="md">
                <ResponsiveContainer width="100%" height="100%">
                  <PieChart>
                    <Pie
                      data={top5IndustryData}
                      cx="50%" cy="50%"
                      innerRadius="40%"
                      outerRadius="68%"
                      paddingAngle={2}
                      dataKey="value"
                      labelLine={false}
                    >
                      {top5IndustryData.map((_, index) => (
                        <Cell key={`cell-${index}`} fill={CHART_COLORS[index % CHART_COLORS.length]} stroke="none" />
                      ))}
                    </Pie>
                    <Tooltip content={<CustomTooltip />} />
                    {legendConfig && <Legend formatter={legendFormatter} {...legendConfig} />}
                  </PieChart>
                </ResponsiveContainer>
              </ChartContainer>
            ) : (
              <div className="d-flex align-items-center justify-content-center py-5" style={{ color: '#a1a1aa', fontSize: '0.875rem' }}>
                {holdingsBreakdownLoading ? 'Loading...' : 'No industry data available'}
              </div>
            )}
          </div>
        </div>
      </div>

      {/* Country breakdown chart */}
      <div className="col-12 col-lg-6">
        <div className="card card-forest h-100">
          <div className="card-body">
            <div className="section-label mb-3">Country Breakdown</div>
            {!holdingsBreakdownLoading && top5CountryData.length > 0 ? (
              <ChartContainer size="md">
                <ResponsiveContainer width="100%" height="100%">
                  <PieChart>
                    <Pie
                      data={top5CountryData}
                      cx="50%" cy="50%"
                      innerRadius="40%"
                      outerRadius="68%"
                      paddingAngle={2}
                      dataKey="value"
                      labelLine={false}
                    >
                      {top5CountryData.map((_, index) => (
                        <Cell key={`cell-${index}`} fill={CHART_COLORS[index % CHART_COLORS.length]} stroke="none" />
                      ))}
                    </Pie>
                    <Tooltip content={<CustomTooltip />} />
                    {legendConfig && <Legend formatter={legendFormatter} {...legendConfig} />}
                  </PieChart>
                </ResponsiveContainer>
              </ChartContainer>
            ) : (
              <div className="d-flex align-items-center justify-content-center py-5" style={{ color: '#a1a1aa', fontSize: '0.875rem' }}>
                {holdingsBreakdownLoading ? 'Loading...' : 'No country data available'}
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  );
};

export default PortfolioDiversificationSection;
